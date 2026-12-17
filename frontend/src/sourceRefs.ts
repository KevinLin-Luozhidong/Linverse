// 正文来源编号标记替换（→ 完整括注）。
// 原在 frontend/src/pages/Assistant.tsx，第六轮抽成独立模块以便回归测试；
// 唯一调用点仍是 Assistant.tsx 的 AnswerCard（body = replaceSourceIds(...)）。
import type { KbRef} from './api'

// 引用核验在后端做（2026-12-10 GPT 方案 2 裁决）：kbRefs 是后端按实际发给模型
// 的来源白名单核验通过的引用，前端直接渲染，不再自己解析正文。
// 剥掉正文里的来源编号标记（U+3010/U+3011 是，写转义防工具吞标记）。
// 项 4（第六轮 GPT-B 裁决，改后措辞）：已核验标记无论位于句末、句中还是文本开头，
// 统一替换成完整括注“（参考《书名》第 X 页）”，不返回裸书名；
// 单页“第X页”，区间“第X–Y页”，缺结束页按起始页处理；书前页（page_start <= 0）
// 显示“书前页”不显示负数；无有效页码或反序异常数据不猜范围，只写书名。
// 越界、未核验、缺少映射的旧存档保留“教材来源N（未核验）”可读占位，
// 绝不能删成语法空洞，也不能拿候选材料冒充核验结果；多来源及 N–M 区间逐号处理，
// 各自完整书名和页码，同书不同范围分别显示，不合成未经来源支持的大范围。
// verifiedRefs 未传（流式输出中、核验结果还没到）时原文不动，等核验结果到了再替换；
// 结果明确为空数组时全部走未核验占位。引用映射始终用原始编号，不因展示去重重编号。
// 复制、分享、存错题本用原始 text，不受替换影响。
export function replaceSourceIds(text: string, verifiedRefs?: KbRef[]): string {
if (!verifiedRefs) return text
const byNo = new Map<number, KbRef>()
verifiedRefs.forEach((r) => { if (r.sourceNo) byNo.set(r.sourceNo, r)})
// 页码标签：单页“第X页”；区间“第X–Y页”；书前页显示“书前页”；
// 无有效页码或反序（end < start）返回 ''，调用方只写书名、不猜范围。
const pageLabel = (r: KbRef): string => {
const start = Number(r.page_start)
if (!Number.isFinite(start)) return ''
if (start <= 0) return '书前页'
const end = r.page_end? Number(r.page_end): start
if (!Number.isFinite(end) || end < start) return ''
return end === start? `第${start}页`: `第${start}–${end}页`
}
// 同一来源整篇只显示一次（2026-12-17 用户反馈引用刷屏）：模型每句都标同一
// 来源时，后续重复括注直接去掉，正文保持干净；去重键是渲染后的括注本身，
// 同书同页的不同编号也只显示一次。只影响展示，不动后端核验与引用卡片。
const seen = new Set<string>()
const renderNo = (n: number): string => {
const r = byNo.get(n)
let out: string
if (!r) out = `教材来源${n}（未核验）`
else {
const page = pageLabel(r)
out = page? `（参考《${r.book}》${page}）`: `（参考《${r.book}》）`
}
if (seen.has(out)) return ''
seen.add(out)
return out
}
return text.replace(/\u3010教材来源\s*(\d+)\s*(?:[–—-]\s*(\d+))?\u3011/g, (_m, a: string, b: string | undefined) => {
const start = parseInt(a, 10)
const end = b? parseInt(b, 10): start
const parts: string[] = []
for (let n = start; n <= end && n <= start + 20; n++) {
const part = renderNo(n)
if (part) parts.push(part)
}
return parts.join('、')
}).replace(/、(?=[。；！？\n]|$)/g, '')
}
