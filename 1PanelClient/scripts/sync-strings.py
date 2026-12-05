#!/usr/bin/env python3
r"""
sync-strings.py — L10n 字符串目录同步工具

配合 Shared/Localization/L10n.swift 使用（key = 简体中文原文）。
因为 L10n.t()/f() 是运行时查表，Xcode 无法静态提取 key，本脚本补齐该环节。

用法（在 1PanelClient/ 目录下运行）：
  python3 scripts/sync-strings.py                     # 扫描源码，同步 key 进 xcstrings（保留已有翻译）
  python3 scripts/sync-strings.py --prune             # 额外删除 xcstrings 中未被源码引用的 key
  python3 scripts/sync-strings.py --apply FILE.json   # 从 JSON（{key: en翻译}）应用英文翻译
  python3 scripts/sync-strings.py --check             # CI 模式：不写文件；缺失/未用/未翻译任一存在即失败

规则：
  - 提取 L10n.t("…") / L10n.f("…") 的字符串字面量（含转义解析）
  - 含插值 \(…) 的字面量视为迁移遗漏，报告 ERROR（应改用 L10n.f + %@ 占位）
  - 本地化上下文（Text/Label/TextField/navigationTitle/…）禁止裸字符串字面量：
    文案一律 L10n.t/f；语言无关数据拼装用 Text(verbatim:) / as String（2026-10 已全量迁移）
  - 新 key 以 state "new" 写入；已有条目保持不动（翻译不丢）
"""

import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent          # 1PanelClient/
SRC_DIRS = [ROOT / "1PanelClient", ROOT / "PanelShared", ROOT / "PanelWidgets"]
XCSTRINGS = ROOT / "PanelShared" / "Shared" / "Localization" / "Localizable.xcstrings"

# 运行时动态查表的 key（enum rawValue / 三元首参 / 本地元组表 喂入 L10n，静态扫描不可见）。
# 2026-10 裸字面量迁移后收敛（166→91）：键一旦在源码以 L10n.t/f 字面量出现，即可从这里
# 移除（未引用检查会自然接管）；新增动态键须验证确为运行时喂入后再加
DYNAMIC_KEYS = {
    "*",
    "/home/user/privkey.pem",
    "1Panel Server",
    "360搜索",
    "Container",
    "GB",
    "Innodb索引命中率",
    "KB",
    "Redis 的内存消耗峰值",
    "SOCKS5",
    "Scheduled Task",
    "Website",
    "file.txt",
    "folder_name",
    "%@ 服务器状态",
    "%@ 重启容器",
    "%@ 执行计划任务",
    "XTOM 镜像站(香港)",
    "XTOM 镜像站(全球)",
    "中科大",
    "读取 %@ 的概览",
    "检查 %@ 的状态",
    "立即执行 %@",
    "对 %@ 进行 %@ 操作",
    "快捷操作",
    "清华大学",
    "网易",
    "选择服务器并列出可操作的容器",
    "不授权",
    "与后端建立连接的超时时间",
    "今日头条",
    "任务「%@」停用失败：%@",
    "任务「%@」启用失败：%@",
    "内存碎片率",
    "创建临时表到磁盘",
    "卸载插件 %@",
    "压缩率",
    "反向代理已保存",
    "反向代理已创建",
    "向后端发送请求的超时时间",
    "向操作系统申请的内存大小",
    "启动 / 停止 / 重启 / 关闭指定容器",
    "启动或停止指定网站",
    "在线检查与 CPU / 内存 / 负载概览",
    "客户端请求的头buffer大小",
    "容器操作",
    "已停用 %ld 个任务",
    "已关闭 SSL",
    "已关闭反向代理",
    "已关闭密码访问",
    "已关闭流量限制",
    "已关闭重定向",
    "已启用 %ld 个任务",
    "已开启 SSL",
    "已开启反向代理",
    "已开启密码访问",
    "已开启流量限制",
    "已开启重定向",
    "已打开表",
    "已运行天数",
    "当前 Redis 使用的内存大小",
    "当前监听端口",
    "必应",
    "总连接数",
    "手动触发一次计划任务",
    "手机上传",
    "执行计划任务",
    "排序后的合并次数",
    "搜狗",
    "更新插件 %@",
    "更新（%ld）",
    "更新（所有）",
    "最大上传文件",
    "最小压缩文件",
    "最近一次 fork() 操作耗费的微秒数",
    "服务器名字的hash表大小",
    "服务器文件",
    "服务器概览",
    "服务器每秒钟执行的命令数量",
    "查找数据库键命中率",
    "查找数据库键失败的次数",
    "查找数据库键成功的次数",
    "查询缓存命中率",
    "检查服务器状态",
    "每小时",
    "每秒事务",
    "每秒查询",
    "没有使用索引的量",
    "没有索引的JOIN量",
    "留空使用当前服务器",
    "百度",
    "神马搜索",
    "等待后端响应的超时时间",
    "粘贴内容",
    "索引命中率",
    "线程缓存命中率",
    "网站启停",
    "网站操作",
    "读取 CPU / 内存 / 负载的当前值",
    "账号已保存",
    "账号已创建",
    "运行以来执行过的命令的总数量",
    "运行以来连接过的客户端的总数量",
    "连接的客户端数量",
    "连接超时时间",
    "重定向已保存",
    "重定向已创建",
    "锁表次数",
}

CALL_RE = re.compile(r'L10n\.[tf]\s*\(\s*"')
# 字符串字面量扫描：起始引号后逐字符处理转义与插值
LIT_START = re.compile(r'"')

# 裸字面量守卫（2026-10 全量迁移后归零，防复发）：本地化上下文首参为裸字符串字面量
# 即违规——提取已关（三开关），裸字面量不会进目录，en 将静默回落中文。拼接表达式
# （"a" + L10n.t(…)）、Text(verbatim:)/as String 写法均不会被命中
BARE_LIT_RE = re.compile(
    r'\b(?:Text|Label|TextField|SecureField|Toggle|Button|Picker|Menu|Link|Stepper'
    r'|Section|LabeledContent|navigationTitle|alert|confirmationDialog|help)\s*\(\s*"'
)


def scan_bare_literals(text: str, rel: str) -> list:
    """扫描本地化上下文中的裸字符串字面量位点（返回「文件:行号」列表）。

    行级预过滤去掉 // 注释行（保留行结构，行号不漂移）。
    """
    code = "\n".join(
        "" if line.lstrip().startswith("//") else line for line in text.splitlines()
    )
    out = []
    for m in BARE_LIT_RE.finditer(code):
        i, n = m.end(), len(code)
        while i < n and code[i] != '"':  # 跳过转义与插值，定位闭引号
            i += 2 if code[i] == "\\" else 1
        j = i + 1
        while j < n and code[j] in " \t\n":
            j += 1
        if j < n and code[j] in ",)":
            out.append(f"{rel}:{code[:m.start()].count(chr(10)) + 1}")
    return out


def extract_keys_from_source(text: str, rel: str, errors: list) -> set:
    """提取一个源文件中 L10n.t/f 调用的字面量 key 集合。"""
    keys = set()
    for m in CALL_RE.finditer(text):
        i = m.end()  # 指向起始引号后的第一个字符
        buf = []
        has_interp = False
        while i < len(text):
            c = text[i]
            if c == "\\":
                nxt = text[i + 1] if i + 1 < len(text) else ""
                if nxt == "(":
                    has_interp = True
                    depth = 1
                    j = i + 2
                    while j < len(text) and depth:
                        if text[j] == "(":
                            depth += 1
                        elif text[j] == ")":
                            depth -= 1
                        j += 1
                    i = j
                    continue
                esc = {"n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\"}.get(nxt, nxt)
                buf.append(esc)
                i += 2
                continue
            if c == '"':
                break
            buf.append(c)
            i += 1
        key = "".join(buf)
        if has_interp:
            errors.append(f"{rel}: L10n.t/f 字面量含插值，请改用 L10n.f 占位符: {key[:40]}…")
            continue
        if key:
            keys.add(key)
    return keys


def swift_unescape(s: str) -> str:
    return s


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--prune", action="store_true", help="删除 xcstrings 中未被引用的 key")
    ap.add_argument("--apply", type=Path, help="从 JSON 文件应用英文翻译")
    ap.add_argument("--check", action="store_true", help="只报告，不修改文件")
    args = ap.parse_args()

    errors, warnings = [], []
    keys = set()
    violations = []
    for d in SRC_DIRS:
        for f in sorted(d.rglob("*.swift")):
            rel = f.relative_to(ROOT)
            src = f.read_text(encoding="utf-8")
            keys |= extract_keys_from_source(src, str(rel), errors)
            violations += scan_bare_literals(src, str(rel))

    if violations:
        sample = ", ".join(violations[:8])
        more = " …" if len(violations) > 8 else ""
        errors.append(
            f"本地化上下文存在 {len(violations)} 处裸字符串字面量（文案改 L10n.t/f，"
            f"数据拼装改 Text(verbatim:)/as String）: {sample}{more}"
        )

    catalog = json.loads(XCSTRINGS.read_text(encoding="utf-8"))
    strings: dict = catalog.get("strings", {})
    catalog["sourceLanguage"] = "zh-Hans"

    applied = 0
    if args.apply:
        table = json.loads(args.apply.read_text(encoding="utf-8"))
        for k, v in table.items():
            entry = strings.setdefault(k, {"extractionState": "manual", "localizations": {}})
            locs = entry.setdefault("localizations", {})
            locs["en"] = {"stringUnit": {"state": "translated", "value": v}}
            applied += 1

    added = 0
    for k in sorted(keys):
        if k in strings:
            continue
        strings[k] = {
            "extractionState": "manual",
            "localizations": {"en": {"stringUnit": {"state": "new", "value": ""}}},
        }
        added += 1

    unused = sorted(set(strings) - keys - DYNAMIC_KEYS)
    missing = sorted(keys - set(strings))

    # 状态归一：Xcode 只认领无显式 extractionState 的条目（翻 stale / 重排序写回）；
    # 全部显式 manual 后其 stale 标记器零候选，构建不再改写本文件
    normalized = 0
    for v in strings.values():
        if v.get("extractionState") != "manual":
            v["extractionState"] = "manual"
            normalized += 1
    pruned = 0
    if args.prune:
        for k in unused:
            del strings[k]
            pruned += 1
    elif unused:
        for k in unused[:20]:
            warnings.append(f"xcstrings 中未被引用: {k}")
        if len(unused) > 20:
            warnings.append(f"… 及另外 {len(unused) - 20} 条（--prune 清理）")

    untranslated = sorted(
        k for k, v in strings.items()
        if not v.get("localizations", {}).get("en", {}).get("stringUnit", {}).get("value")
    )

    # CI 门禁（--check）：未引用 / 未翻译 / 源码有而目录缺 / 非 manual 状态 任一存在
    # 即失败。历史背景：Xcode GUI 构建曾持续改写目录——新增提取靠关三开关堵死
    # （SWIFT_EMIT_LOC_STRINGS + LOCALIZED_STRING_SWIFTUI_SUPPORT +
    # LOCALIZATION_EXPORT_SUPPORTED，项目级 2026-10，Xcode 27.1 实测生效）；残留的
    # stale 标记器只认领无显式 extractionState 的条目，全量显式 manual 后零候选。
    # 若目录再被 Xcode 改写（状态翻转/键序重排），重跑本脚本即自愈归一。
    # 注意：提取关闭后新增裸 SwiftUI 字面量不再自动进目录（en 回退中文且本脚本不可见），
    # 新 UI 文案一律走 L10n.t/f；散落 Text 字面量迁移仍为后续项。写入模式不判：
    # sync 新增 key 本就先未翻译再 --apply
    if args.check:
        if unused:
            errors.append(f"xcstrings 存在 {len(unused)} 条未被引用的 key（本地运行 --prune 清理）")
        if missing:
            sample = ", ".join(repr(k) for k in missing[:5])
            more = " …" if len(missing) > 5 else ""
            errors.append(f"源码引用但目录缺失 {len(missing)} 条 key: {sample}{more}（运行 sync-strings.py 同步）")
        if normalized:
            errors.append(f"xcstrings 存在 {normalized} 条非 manual 状态条目（Xcode 构建写入，重跑 sync-strings.py 自愈归一）")
        if untranslated:
            sample = ", ".join(repr(k) for k in untranslated[:5])
            more = " …" if len(untranslated) > 5 else ""
            errors.append(f"xcstrings 存在 {len(untranslated)} 条未翻译 key（en 为空）: {sample}{more}")

    catalog["strings"] = {k: strings[k] for k in sorted(strings)}
    if not args.check:
        XCSTRINGS.write_text(
            json.dumps(catalog, ensure_ascii=False, indent=2, separators=(",", " : ")) + "\n",
            encoding="utf-8",
        )

    print(f"源码 key: {len(keys)}  目录条目: {len(strings)}  新增: {added}  pruned: {pruned}  应用翻译: {applied}  状态归一: {normalized}")
    print(f"未翻译(en 为空): {len(untranslated)}")
    for e in errors:
        print(f"ERROR  {e}")
    for w in warnings:
        print(f"WARN   {w}")
    if errors:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
