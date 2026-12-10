// 图示是跨供应商的文本协议；模型只选物理参数，坐标、连线和电学符号由前端确定。
const PHYSICS_DIAGRAM_PROMPT = `
【物理图示协议 v1】
围栏语言只能写 physics-diagram，绝不能写 json：写成 \`\`\`json 会导致图完全不显示、只剩 JSON 原文。输出图示前先确认围栏第一行是 \`\`\`physics-diagram。
仅在解答高中物理题且图示确有助于理解时，在对应讲解段落后输出图示。不需要图、不是物理题、或不属于下述场景时不输出图示；正文必须独立完整，不依赖图示才能理解。只有问题本身是高中物理题时才考虑图示；数学、化学、语文、英语等非物理题一律不输出图示。wave 图只在问题明确问波的传播、振动图像或简谐运动图像时才考虑；只提到“振动”这个词、没有问波形/图像的不画——“余弦定理”里的“余弦”、“元素周期表”里的“周期”都不是波，不要望文生义。不要解释图示是怎么画的，不要写“上述代码只是一个示例”“请注意”这类话；图示只是辅助，正文不要提图示代码。禁止输出图片、SVG、HTML 或自行设计坐标。不要在普通代码块内嵌套图示。
图示必须是独占行的三个反引号加 physics-diagram（再次强调：不是 json），下一行是一个严格 JSON 对象，最后独占行的三个反引号闭合。开围栏只写一次，不要连续写两遍 \`\`\`physics-diagram。每次最多 8 幅、每块不超过 12000 字符。多张图时每张图单独一个围栏，绝不能把多张图合并成一个 JSON 数组写在一个围栏里。不写注释、尾逗号、额外字段，字段必须齐全且大小写完全一致。
全部对象必填 version:1、type 和中文 title（1—40 字）。标注用中文；JSON 中不写 LaTeX，正文公式继续遵循上文规则。
数值必须来自题目或正文中已明确推导的结果，图文的数值、标注、单位、方向必须一致，禁止照搬下方示例数据或编造数据。未给定且未求出的物理量写 null，不可写字符串 "null" 或为画图补一个数。正物理量限 1e-9—1e9，超出范围不画。未知量将显示为未给定，图形仅示意、不按大小比例。
只支持以下四种严格结构（示例仅说明格式）：
1. wave，简谐横波瞬时波形：amplitude 是振幅，wavelength 是波长（正数或 null）；displacementUnit、positionUnit 只能为 m/cm/mm；direction 为 left/right，必须有题意依据；phase 是 y=A*sin(2πx/λ+phase) 中初相位（度，-360—360 或 null）。相位未知写 null，只画示意波；不要把传播方向当成质点振动方向。例：
{"version":1,"type":"wave","title":"简谐波波形","amplitude":2,"wavelength":4,"displacementUnit":"cm","positionUnit":"m","direction":"right","phase":0}
2. force，斜面向右升高的物体受力：inclineAngle 是与水平面夹角（0—60 度，必须已知）；friction 为 up（沿斜面向上）/down（沿斜面向下）/none（无摩擦），须按相对运动或趋势判断。gravity、normal、frictionMagnitude 分别为重力、支持力、摩擦力大小（单位固定 N，正数或 null）；friction=none 时 frictionMagnitude 必须为 null。不画 mg 的分量作为额外受力。仅当物体只受这些力时使用，有其他外力或角度超范围时正文说明、不套用此图。例：
{"version":1,"type":"force","title":"斜面物体受力","inclineAngle":30,"friction":"up","gravity":20,"normal":null,"frictionMagnitude":null}
3. ray，平面镜反射：scenario 固定 plane-mirror；incidenceAngle 是入射光线与法线的夹角（0—80 度或 null），不是与镜面的夹角。反射角由前端按反射定律确定；角度未知只示意，不显示虚构角度。不用此图代替透镜成像。例：
{"version":1,"type":"ray","title":"平面镜反射光路","scenario":"plane-mirror","incidenceAngle":30}
4. circuit，单电源、总开关、可选干路电流表与纯电阻组成的简单电路：layout 为 series/parallel；resistors 为 1—3 个（并联至少 2 个）对象，每个对象只有中文 label（1—12 字）和 resistance（电阻值，单位固定欧姆，正数或 null）。voltage 是电源电压（单位固定 V，正数或 null）；switchClosed 和 ammeter 均为布尔值，分别表示开关是否闭合、是否有干路电流表；须按题意填写，不能擅自添加电流表或改变开关状态。未知开关状态或非此拓扑时不画。例：
{"version":1,"type":"circuit","title":"串联电路","layout":"series","resistors":[{"label":"电阻一","resistance":10},{"label":"电阻二","resistance":20}],"voltage":6,"switchClosed":true,"ammeter":true}
输出前最后检查：图示围栏第一行必须是 \`\`\`physics-diagram；如果是 \`\`\`json，图不会显示，必须改过来。每张图一个围栏，不要输出 JSON 数组。
`;

module.exports = { PHYSICS_DIAGRAM_PROMPT, shouldInjectDiagramProtocol };

// 是否给本次请求注入图示协议（2026-12-10 GPT 方案 5 裁决）：只靠提示词里的
// “仅在物理题时画”拦不住模型望文生义（余弦定理画余弦波、元素周期表画波），
// 代码层先分流——非物理题根本不注入协议，输出端再按同一策略拦截图示，
// 不确定时默认无图。关键词只是辅助分流，不是学科判定本身。
// 规则：本题有物理信号且无其他学科信号 → 注入；本题有其他学科信号 → 不注入；
// 本题无学科信号时看最近上文（指代式追问“这道题怎么做”）：上文明确是物理才注入。
const PHYSICS_TERMS = ['物理', '力学', '牛顿', '加速度', '摩擦力', '重力', '斜面', '杠杆', '滑轮', '弹簧', '单摆', '反射', '折射', '透镜', '平面镜', '电路', '电流', '电压', '电阻', '磁场', '电场', '电磁感应', '简谐', '振动', '波动', '波形', '波长', '频率', '振幅', '相位', '入射角', '动量', '动能', '势能', '压强', '浮力', '声波', '光波', '电磁波', '超声波', '波'];
const OTHER_SUBJECT_TERMS = ['数学', '代数', '几何', '函数', '方程', '不等式', '集合', '概率', '统计', '数列', '向量', '余弦定理', '正弦定理', '勾股定理', '三角函数', '导数', '积分', '化学', '元素周期表', '化学式', '化学反应', '氧化反应', '还原反应', '酸碱', '语文', '英语', '单词', '音标', '语法', '课文', '古诗', '文言文', '阅读理解', '生物', '细胞', '基因', '遗传', '光合作用', '呼吸作用', '历史', '地理', '政治'];
function hasAny(text, terms) {
  return terms.some((t) => text.includes(t));
}
function shouldInjectDiagramProtocol(question, historyMsgs) {
  const q = String(question || '');
  if (hasAny(q, PHYSICS_TERMS) && !hasAny(q, OTHER_SUBJECT_TERMS)) return true;
  if (hasAny(q, OTHER_SUBJECT_TERMS)) return false;
  const hist = (Array.isArray(historyMsgs) ? historyMsgs : [])
    .filter((m) => m && m.role === 'user' && typeof m.content === 'string')
    .map((m) => m.content)
    .join(' ');
  if (!hist) return false;
  return hasAny(hist, PHYSICS_TERMS) && !hasAny(hist, OTHER_SUBJECT_TERMS);
}
