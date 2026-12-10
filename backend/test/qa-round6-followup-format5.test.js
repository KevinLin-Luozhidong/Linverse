// 问答第六轮跟进：格式 5 来源级受保护范围（2026-12-10，GPT 裁决）
// - “来源头”扩为来源级受保护范围：headerText、全部 extraHeaderTexts 的开头
//   精确匹配、各 bodyPart 开头的身份引导前缀（【教材插图】＋书名＋页码／前言＋
//   首个冒号）、“标注：”标签本身（不含其后事实）。
// - findVerbatimRuns 三阶段（探针／扩展／最终来源）一律按完整正文 occurrence
//   判定；format5RunCoversClaims 前置同一谓词作防御性复核。
// - 边界口径除“嵌入式来源头”补强外全不变：15 不认领／16 认领、题干复述／
//   跨 chunk／多源歧义／纯数字不认领、demand 音标卡继续认领来源 2、
//   fb-Q7／fb-Q10 继续 unverified。
// 只测 backend/src/routes/ai.js 的纯函数，不出网。
// 注意：本文件含【教材来源N】字面量（第六轮教训：muse.write 会吞该字面量，
// 本文件经 Python 生成并逐条核对过字面量完整；以后改动含该字面量的行须同样核对）。
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const {
  verifyCitations, findVerbatimRuns, format5RunCoversClaims,
  analyzeQuestion, parseQuestionSlots, runHasEligibleBodyOccurrence,
  buildProtectedHeaderRanges,
} = require('../src/routes/ai.js')._test;

const REF = (sourceNo, book, page_start = 1, page_end = 1) => ({ sourceNo, book, page_start, page_end });
const SS = (sourceNo, headerText, bodyParts, extraHeaderTexts = []) =>
  ({ sourceNo, headerText, bodyParts, extraHeaderTexts });
const cpArray = (s) => Array.from(String(s || '').normalize('NFC').replace(/\s+/gu, ''));

// ---------- Q13-1B 原始材料（AB 日志 logs/q13-1b.log，与生产一致） ----------
const Q13_QUESTION = '练习册上找单词';
const Q13_REFS = [{"book": "人教版高中英语必修第一册", "chapter": "WORKBOOK", "section": "", "page_start": 89, "page_end": 89, "sourceNo": 1}, {"book": "人教版高中英语必修第一册", "chapter": "UNIT 2 TRAVELLING AROUND", "section": "", "page_start": 25, "page_end": 25, "sourceNo": 2}, {"book": "人教版高中英语必修第二册", "chapter": "WORKBOOK", "section": "", "page_start": 61, "page_end": 61, "sourceNo": 3}, {"book": "人教版高中英语必修第三册", "chapter": "WORKBOOK", "section": "", "page_start": 117, "page_end": 117, "sourceNo": 4}, {"book": "人教版高中英语必修第二册", "chapter": "WORKBOOK", "section": "", "page_start": 115, "page_end": 115, "sourceNo": 5}];
const Q13_SS = [{"sourceNo": 1, "headerText": "【教材来源1】《人教版高中英语必修第一册》人教版高中英语必修第一册｜WORKBOOK，第89页", "bodyParts": ["【教材插图】人教版高中英语必修第一册\nWORKBOOK\n第89页其他：这是一张英语单词搜索游戏（Word Search）的插图，用于练习词汇查找。\n标注：O U P C H F M O B G J N L；R U A R B M C R A C K Z U；E L B A W T F S P H X W R；S E N S I W A S M V D S E；C Y M H T N S U R V I V E；U I S M O L H F I S Y D G；E E V A E H O F W T R A P；T S U P P L Y E T C E C A；S T R I K E A R K K H H P"], "extraHeaderTexts": []}, {"sourceNo": 2, "headerText": "【教材来源2】《人教版高中英语必修第一册》人教版高中英语必修第一册｜UNIT 2 TRAVELLING AROUND，第25页", "bodyParts": ["【教材插图】人教版高中英语必修第一册\nUNIT 2 TRAVELLING AROUND\n第25页表格：英语发音练习表，通过单词分组展示不同字母组合的读音。\n标注：ck；ch；tch；ph；sh；th；th；wh；wh；ng；qu；gu；igh；kn；mb；wr；c；c；g；g；x；x；ck：ticket、pack；ch：search、check；tch：catch、Dutch；ph：photo、graph；sh：wish、shock；th：thing、think；th：weather、neither；wh：when、what；wh：who、whose；ng：song、wing；qu：quarter、request；gu：guest、guide；igh：high、night；kn：know、knee；mb：climb、comb；wr：write、wrist；c：copy、local；c：face、twice；g：green、blog；g：large、general；x：text、except；x：exam、exact"], "extraHeaderTexts": []}, {"sourceNo": 3, "headerText": "【教材来源3】《人教版高中英语必修第二册》人教版高中英语必修第二册｜WORKBOOK，第61页", "bodyParts": ["【教材插图】人教版高中英语必修第二册\nWORKBOOK\n第61页其他：这是一个单词搜索游戏（Word Search Puzzle）的网格，用于找出隐藏在字母矩阵中的单词。\n标注：E R U P T；P R E S S；S S E N O；B N O I T；S U I P R；K E E V A；F L A S C；H I P R O"], "extraHeaderTexts": []}, {"sourceNo": 4, "headerText": "【教材来源4】《人教版高中英语必修第三册》人教版高中英语必修第三册｜WORKBOOK，第117页", "bodyParts": ["【教材插图】人教版高中英语必修第三册\nWORKBOOK\n第117页表格 Irregular Verbs：不规则动词表（Irregular Verbs）第 1 页：be–put，共 66 个动词；左表与右表各列原形、过去式、过去分词三列。\n标注：Verb Past tense Past participle；be (am, is, are) was, were been；bear bore born, borne；beat beat beaten；become became become；begin began begun；bet bet bet；bite bit bitten；blow blew blown；break broke broken；bring brought brought；build built built；burn burnt/burned burnt/burned；buy bought bought；catch caught caught；choose chose chosen；come came come；cost cost cost；cut cut cut；deal dealt dealt；dig dug dug；do (does) did done；draw drew drawn；dream dreamt/dreamed dreamt/dreamed；drink drank drunk；drive drove driven；eat ate eaten；fall fell fallen；feed fed fed；feel felt felt；fight fought fought；find found found；fly flew flown；forget forgot forgotten；forgive forgave forgiven；get got got/gotten；give gave given；go went gone；grow grew grown；hang（悬挂） hung hung；have (has) had had；hear heard heard；hide hid hidden；hit hit hit；hold held held；hurt hurt hurt；keep kept kept；know knew known；lay laid laid；lead led led；lean leant/leaned leant/leaned；leap leapt/leaped leapt/leaped；learn learnt/learned learnt/learned；leave left left；lend lent lent；let let let；lie（躺） lay lain；light lit/lighted lit/lighted；lose lost lost；make made made；mean meant meant；meet met met；mistake mistook mistaken；overcome overcame overcome；oversleep overslept overslept；pay paid paid；put put put"], "extraHeaderTexts": []}, {"sourceNo": 5, "headerText": "【教材来源5】《人教版高中英语必修第二册》人教版高中英语必修第二册｜WORKBOOK，第115页", "bodyParts": ["【教材插图】人教版高中英语必修第二册\nWORKBOOK\n第115页表格 Irregular Verbs：不规则动词表（Irregular Verbs）第 2 页：read–write，共 42 个动词；左表与右表各列原形、过去式、过去分词三列。\n标注：Verb Past tense Past participle；read /riːd/ read /red/ read /red/；ride rode ridden；ring rang rung；rise rose risen；run ran run；say said said；see saw seen；sell sold sold；send sent sent；set set set；shake shook shaken；shine shone shone；shoot shot shot；show showed shown；shut shut shut；sing sang sung；sit sat sat；sleep slept slept；slide slid slid；smell smelt/smelled smelt/smelled；speak spoke spoken；speed sped/speeded sped/speeded；spell spelt/spelled spelt/spelled；spend spent spent；spread spread spread；stand stood stood；steal stole stolen；stick stuck stuck；strike struck struck/stricken；sweep swept swept；swim swam swum；take took taken；teach taught taught；tell told told；think thought thought；throw threw thrown；understand understood understood；upset upset upset；wake woke woken；wear wore worn；win won won；write wrote written"], "extraHeaderTexts": []}];
const Q13_ANSWER = "根据提供的教材内容和图片描述，我们可以进行以下操作：\n\n1. **找到单词**：\n   - 在给定的字母矩阵中寻找单词。\n\n2. **示例**：\n   - 例如，在【教材插图】人教版高中英语必修第一册WORKBOOK第89页中，我们可以找到单词 \"UP\" 和 \"CH\"。\n\n3. **注意**：\n   - 找到单词时，确保它们是完整的，并且符合题目要求。\n\n希望这些信息对你有帮助！如果有任何具体的问题或者需要进一步的帮助，请告诉我。";
// 隔离格式 5 的对照答案：与原文答案相同，仅去掉“第89页”（使格式 4 不触发）。
const Q13_ANSWER_NOPAGE = "根据提供的教材内容和图片描述，我们可以进行以下操作：\n\n1. **找到单词**：\n   - 在给定的字母矩阵中寻找单词。\n\n2. **示例**：\n   - 例如，在【教材插图】人教版高中英语必修第一册WORKBOOK中，我们可以找到单词 \"UP\" 和 \"CH\"。\n\n3. **注意**：\n   - 找到单词时，确保它们是完整的，并且符合题目要求。\n\n希望这些信息对你有帮助！如果有任何具体的问题或者需要进一步的帮助，请告诉我。";
const Q13_HEAD_RUN = '【教材插图】人教版高中英语必修第一册WORKBOOK第89页';
const FIG1_HEADER = '【教材来源1】《人教版高中英语必修第一册》人教版高中英语必修第一册｜WORKBOOK，第89页';
const FIG1_PART = '【教材插图】人教版高中英语必修第一册\nWORKBOOK\n第89页其他：这是一张英语单词搜索游戏（Word Search）的插图，用于练习词汇查找。\n标注：O U P C H F M O B G J N L；R U A R B M C R A C K Z U；E L B A W T F S P H X W R；S E N S I W A S M V D S E；C Y M H T N S U R V I V E；U I S M O L H F I S Y D G；E E V A E H O F W T R A P；T S U P P L Y E T C E C A；S T R I K E A R K K H H P';

describe('Round6 跟进：格式 5 来源级受保护范围（GPT 裁决）', () => {
  it('1. Q13-1B 完整复现：身份引导 run 不再产生候选', () => {
    assert.equal(Array.from(Q13_HEAD_RUN).length, 30, '原 run 为 30 码点');
    const runs = findVerbatimRuns(Q13_ANSWER, Q13_SS, { question: Q13_QUESTION });
    assert.deepEqual(runs, []);
    assert.equal(
      runHasEligibleBodyOccurrence({ sourceIdx: 0, runStr: Q13_HEAD_RUN }, Q13_SS),
      false, '原 header-only run 无完整正文 occurrence');
  });
  it('1b. 防御检查：原 header-only run 直接送入格式 5 应为 false', () => {
    const run = { sourceIdx: 0, runStr: Q13_HEAD_RUN };
    const qInfo = analyzeQuestion(Q13_QUESTION);
    const slots = parseQuestionSlots(Q13_QUESTION);
    assert.equal(slots.length, 0, 'Q13 无槽位');
    assert.equal(
      format5RunCoversClaims(run, Q13_ANSWER, Q13_SS, { question: Q13_QUESTION }, qInfo, slots),
      false, '防御谓词在 slots 为空之前即返回 false');
  });
  it('1c. 隔离格式 5 后：无页码的同款答案应为 unverified', () => {
    const runs = findVerbatimRuns(Q13_ANSWER_NOPAGE, Q13_SS, { question: Q13_QUESTION });
    assert.deepEqual(runs, []);
    const r = verifyCitations(Q13_ANSWER_NOPAGE, Q13_REFS, { question: Q13_QUESTION, sentSources: Q13_SS });
    assert.equal(r.status, 'unverified');
    assert.deepEqual(r.verified, []);
  });
  it('1d. 已知残留：原文答案仍经格式 4 的“第89页”认领 [1]（非格式 5，本轮不改）', () => {
    // 格式 5 本轮已堵（见 1. 的 runs []）；但答案明文写了“第89页”，格式 4
    // “只有页码的简写”既有规则仍会命中唯一 p89 来源。这张卡是否算假认领，
    // 取决于“来源是否支持 UP/CH 是单词”这一主张——属“核验不审内容对口”
    // 单独立项范围，不在本轮格式 5 修法内。本测试把该行为钉住，免得后人
    // 误当成格式 5 回归。
    const r = verifyCitations(Q13_ANSWER, Q13_REFS, { question: Q13_QUESTION, sentSources: Q13_SS });
    assert.equal(r.status, 'verified');
    assert.deepEqual(r.verified.map((v) => v.sourceNo), [1]);
  });
  it('受保护范围构造：图片块前缀 [0,33)＋“标注：”标签本身', () => {
    const src = Q13_SS[0];
    const ranges = buildProtectedHeaderRanges(src, cpArray(FIG1_PART));
    assert.deepEqual(ranges, [[0, 33], [70, 73]]);
  });
  it('2. 图片块头引导语：头前缀不认领，冒号后 16 码点事实可认领', () => {
    const part = '【教材插图】人教版高中英语必修第一册WORKBOOK第89页：这是一张英语单词搜索游戏的插图。';
    const refs = [REF(1, '人教版高中英语必修第一册', 89, 89)];
    const ss = [SS(1, FIG1_HEADER, [part])];
    const headOnly = findVerbatimRuns(Q13_HEAD_RUN, ss, { question: Q13_QUESTION });
    assert.deepEqual(headOnly, [], '只抄头前缀不得产生候选');
    const fact = '这是一张英语单词搜索游戏的插图。';
    assert.equal(Array.from(fact).length, 16);
    const r = verifyCitations(fact, refs, { question: Q13_QUESTION, sentSources: ss });
    assert.equal(r.status, 'verified');
    assert.deepEqual(r.verified.map((v) => v.sourceNo), [1]);
  });
  it('3. bodyParts 完全等于 headerText：不认领', () => {
    const h = '【教材来源1】《人教版高中数学必修第一册》第一章集合与常用逻辑用语，前言';
    const refs = [REF(1, '人教版高中数学必修第一册', 0, 0)];
    const ss = [SS(1, h, [h])];
    const ans = '《人教版高中数学必修第一册》第一章集合与常用逻辑用语，前言';
    assert.deepEqual(findVerbatimRuns(ans, ss, { question: '这道题怎么做' }), []);
    const r = verifyCitations(ans, refs, { question: '这道题怎么做', sentSources: ss });
    assert.equal(r.status, 'unverified');
    assert.deepEqual(r.verified, []);
  });
  it('4. extraHeaderTexts 作为 FAQ 头：不认领', () => {
    const faqHeader = '【候选教材资料｜教材来源2】\n出处：《人教版高中化学必修第一册》前言';
    const refs = [
      REF(1, '人教版高中化学必修第一册', 133, 133),
      REF(2, '人教版高中化学必修第一册', 133, 133),
    ];
    const ss = [
      SS(1, '【教材来源1】《人教版高中化学必修第一册》附录，第133页', ['无关内容。']),
      SS(2, '【教材来源2】《人教版高中化学必修第一册》附录，第133页', [faqHeader], [faqHeader]),
    ];
    assert.deepEqual(findVerbatimRuns(faqHeader, ss, { question: '这道题怎么做' }), []);
    const r = verifyCitations(faqHeader, refs, { question: '这道题怎么做', sentSources: ss });
    assert.equal(r.status, 'unverified');
    assert.deepEqual(r.verified, []);
  });
  it('5. run 从头部跨入正文：不认领', () => {
    const part = '【教材插图】人教版高中数学必修第一册前言其他：集合的表示方法有列举法和描述法两种。';
    const header = '【教材来源1】《人教版高中数学必修第一册》第一章集合与常用逻辑用语，前言';
    const refs = [REF(1, '人教版高中数学必修第一册', 0, 0)];
    const ss = [SS(1, header, [part])];
    const ans = '必修第一册前言其他：集合的表示方法有列举法';
    assert.deepEqual(findVerbatimRuns(ans, ss, { question: '这道题怎么做' }), []);
    const r = verifyCitations(ans, refs, { question: '这道题怎么做', sentSources: ss });
    assert.equal(r.status, 'unverified');
    assert.deepEqual(r.verified, []);
  });
  it('6. run 完全位于正文且长度 16：继续认领', () => {
    const refs = [REF(1, '人教版高中英语必修第一册', 89, 89)];
    const ss = [SS(1, FIG1_HEADER, [FIG1_PART])];
    const fact = '这是一张英语单词搜索游戏（WordSearch）的插图';
    const runs = findVerbatimRuns(fact, ss, { question: Q13_QUESTION });
    assert.equal(runs.length, 1);
    assert.equal(runs[0].sourceIdx, 0);
    const r = verifyCitations(fact, refs, { question: Q13_QUESTION, sentSources: ss });
    assert.equal(r.status, 'verified');
    assert.deepEqual(r.verified.map((v) => v.sourceNo), [1]);
  });
  it('7. 同一字符串头部有一次、正文有一次：正文 occurrence 可认领', () => {
    const part = '【教材插图】人教版高中英语必修第一册WORKBOOK第89页：本题在人教版高中英语必修第一册WORKBOOK第89页的矩阵含有单词。';
    const refs = [REF(1, '人教版高中英语必修第一册', 89, 89)];
    const ss = [SS(1, FIG1_HEADER, [part])];
    const ans = '人教版高中英语必修第一册WORKBOOK第89页的矩阵含有单词。';
    const runs = findVerbatimRuns(ans, ss, { question: Q13_QUESTION });
    assert.equal(runs.length, 1);
    assert.equal(runs[0].sourceIdx, 0);
    assert.ok(runs[0].bodyOccurrences.some((o) => o.startCP >= 31), '认领须凭正文那次命中（头前缀止于 31）');
    const r = verifyCitations(ans, refs, { question: Q13_QUESTION, sentSources: ss });
    assert.equal(r.status, 'verified');
    assert.deepEqual(r.verified.map((v) => v.sourceNo), [1]);
  });
  it('8. 正文中间出现书名／页码，但不是引导前缀：不应被误屏蔽', () => {
    const part = '本题在正文中明确说明，人教版高中英语必修第一册第89页的矩阵含有单词。';
    const refs = [REF(1, '人教版高中英语必修第一册', 89, 89)];
    const ss = [SS(1, FIG1_HEADER, [part])];
    const ans = '人教版高中英语必修第一册第89页的矩阵含有单词';
    const runs = findVerbatimRuns(ans, ss, { question: Q13_QUESTION });
    assert.equal(runs.length, 1);
    assert.equal(runs[0].sourceIdx, 0);
    const r = verifyCitations(ans, refs, { question: Q13_QUESTION, sentSources: ss });
    assert.equal(r.status, 'verified');
    assert.deepEqual(r.verified.map((v) => v.sourceNo), [1]);
  });
  it('9. 15／16 码点和补充平面汉字边界回归', () => {
    const BODY = '集合的表示方法有列举法和描述法两种';
    assert.equal(Array.from(BODY).length, 17);
    const refs = [
      REF(1, '数学必修一', 3, 4),
      REF(2, '英语必修一', 69, 69),
    ];
    const sent = (parts1, parts2) => ([
      SS(1, '【教材来源1】《数学必修一》第一章，第3-4页', parts1),
      SS(2, '【教材来源2】《英语必修一》UNIT 5，第69页', parts2 || []),
    ]);
    const r15 = verifyCitations(`答：${BODY.slice(0, 15)}`, refs, { question: '这道题怎么做', sentSources: sent([BODY]) });
    assert.equal(r15.verified.length, 0, '15 码点不得认领');
    const r16 = verifyCitations(`答：${BODY.slice(0, 16)}`, refs, { question: '这道题怎么做', sentSources: sent([BODY]) });
    assert.deepEqual(r16.verified.map((v) => v.sourceNo), [1]);
    const frag15 = '一二三四五六七八九十甲乙丙丁𬭳';
    const frag16 = '一二三四五六七八九十甲乙丙丁戊𬭳';
    assert.equal(Array.from(frag15).length, 15);
    assert.equal(Array.from(frag16).length, 16);
    const body = `元素对照：${frag16}。`;
    const no = verifyCitations(`答：${frag15}`, refs, { question: '这道题怎么做', sentSources: sent([body]) });
    assert.equal(no.verified.length, 0, '按码点算只有 15，不得认领');
    const yes = verifyCitations(`答：${frag16}`, refs, { question: '这道题怎么做', sentSources: sent([body]) });
    assert.deepEqual(yes.verified.map((v) => v.sourceNo), [1]);
  });
  it('10. 题干复述、跨 chunk、多源歧义、纯数字回归', () => {
    const BODY = '集合的表示方法有列举法和描述法两种';
    const refs = [
      REF(1, '数学必修一', 3, 4),
      REF(2, '英语必修一', 69, 69),
    ];
    const sent = (parts1, parts2) => ([
      SS(1, '【教材来源1】《数学必修一》第一章，第3-4页', parts1),
      SS(2, '【教材来源2】《英语必修一》UNIT 5，第69页', parts2 || []),
    ]);
    const restate = verifyCitations('集合的表示方法有哪些', refs, {
      question: '集合的表示方法有哪些',
      sentSources: sent(['集合的表示方法有列举法和描述法。']),
    });
    assert.equal(restate.verified.length, 0, '题干复述先屏蔽，剩下的不足 16 码点');
    const a = '甲乙丙丁戊己庚辛壬癸';
    const b = '子丑寅卯辰巳午未申酉';
    const cross = verifyCitations(`答：${a}${b}`, refs, {
      question: '这道题怎么做',
      sentSources: sent([a, b]),
    });
    assert.equal(cross.verified.length, 0, '命中不得跨原始 chunk 拼凑');
    const amb = verifyCitations(`答：${BODY}`, refs, {
      question: '这道题怎么做',
      sentSources: sent([BODY], [BODY]),
    });
    assert.equal(amb.verified.length, 0, '歧义时不得擅自选 top-1');
    const digits = verifyCitations('答案是 1234567890123456。', refs, {
      question: '这道题怎么做',
      sentSources: sent(['某数 1234567890123456。']),
    });
    assert.equal(digits.verified.length, 0, '纯数字串不认领');
  });
  it('11. demand 音标卡回归', () => {
    const refs = [
      REF(1, '人教版高中英语必修第一册', 69, 69),
      REF(2, '人教版高中英语必修第一册', 69, 69),
    ];
    const ss = [
      SS(1, '【教材来源1】《人教版高中英语必修第一册》UNIT 5，第69页', ['无关内容。']),
      SS(2, '【教材来源2】《人教版高中英语必修第一册》UNIT 5，第69页', ['demand 的音标是 /dɪˈmɑːnd/，意思是要求与需求。']),
    ];
    const r = verifyCitations('demand 的音标是 /dɪˈmɑːnd/，意思是要求与需求。', refs, {
      question: 'demand 的音标是什么',
      sentSources: ss,
    });
    assert.equal(r.status, 'verified');
    assert.deepEqual(r.verified.map((v) => v.sourceNo), [2]);
  });
  it('12. fb-Q7、fb-Q10 回归', () => {
    const q7 = '元素周期表里 106 号以后的格子有没有写价层电子排布';
    const refs7 = [
      REF(1, '人教版高中化学必修第二册', 133, 133),
      REF(2, '人教版高中化学必修第一册', 133, 133),
      REF(3, '人教版高中化学必修第一册', 105, 105),
      REF(4, '人教版高中化学必修第一册', 106, 106),
      REF(5, '人教版高中化学必修第一册', 107, 107),
    ];
    const ss7 = [
      SS(1, '头', ['106 Sg 至 118 Og 格的价层电子排布见附表。']),
      SS(2, '头', ['元素周期表：按原子序数排列的 118 种元素，每格含原子序数、符号、名称和相对原子质量，1～105 号元素格含价层电子排布（106 Sg 至 118 Og 格未列出价层电子排布）；附镧系、锕系及示例格说明。']),
      SS(3, '头', ['无关内容。']),
      SS(4, '头', ['无关内容。']),
      SS(5, '头', ['表 4-5 元素周期表：第一、第二周期的 1~10 号元素的原子序数、名称、符号、核外电子排布、原子半径和主要化合价。']),
    ];
    const ans7 = '根据提供的教材内容，表格 4-5 中第一、第二周期的 1~10 号元素的原子序数、名称、符号、核外电子排布、原子半径和主要化合价已经列出。但是，106 号以后的格子没有写价层电子排布。';
    const r7 = verifyCitations(ans7, refs7, { question: q7, sentSources: ss7 });
    assert.equal(r7.status, 'unverified');
    assert.deepEqual(r7.verified, []);
    const q10 = '沁园春·长沙是哪一课';
    const refs10 = [REF(1, '人教版高中语文必修上册', 1, 1)];
    const ss10 = [SS(1, '头', ['沁园春·长沙是《人教版高中语文必修上册》第一单元的一篇课文。'])];
    const r10 = verifyCitations('沁园春·长沙是《人教版高中语文必修上册》第一单元的一篇课文。', refs10, { question: q10, sentSources: ss10 });
    assert.equal(r10.status, 'unverified');
    assert.deepEqual(r10.verified, []);
  });
  it('13. 无模板普通正文长串继续保持既有行为', () => {
    const refs = [REF(1, '人教版高中数学必修第一册', 20, 20)];
    const ss = [SS(1, '头', ['集合的表示方法有列举法和描述法两种，描述法用集合中元素的共同特征来表示集合。'])];
    const r = verifyCitations('集合的表示方法有列举法和描述法两种，描述法用集合中元素的共同特征来表示集合。', refs, { question: '这道题怎么做', sentSources: ss });
    assert.equal(r.status, 'verified');
    assert.deepEqual(r.verified.map((v) => v.sourceNo), [1]);
  });
});
