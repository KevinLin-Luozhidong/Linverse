// 物理图示协议回归：前后端共用校验器，供应商只用本地响应桩，不访问网络。
const { before, describe, it } = require('node:test');
const assert = require('node:assert/strict');
const { ask, askStream } = require('../src/ai/providers');
const { PHYSICS_DIAGRAM_PROMPT } = require('../src/ai/physicsDiagramPrompt');

let validatePhysicsDiagram, parsePhysicsDiagram, splitPhysicsDiagrams, sanitizePhysicsDiagrams;
before(async () => {
  ({ validatePhysicsDiagram, parsePhysicsDiagram, splitPhysicsDiagrams, sanitizePhysicsDiagrams } = await import('../../shared/physicsDiagram.mjs'));
});

const examples = [
  { version: 1, type: 'wave', title: '简谐波', amplitude: 2, wavelength: 4, displacementUnit: 'cm', positionUnit: 'm', direction: 'right', phase: 0 },
  { version: 1, type: 'force', title: '斜面受力', inclineAngle: 30, friction: 'up', gravity: 20, normal: null, frictionMagnitude: null },
  { version: 1, type: 'ray', title: '平面镜反射', scenario: 'plane-mirror', incidenceAngle: 30 },
  { version: 1, type: 'circuit', title: '串联电路', layout: 'series', resistors: [{ label: '电阻一', resistance: 10 }, { label: '电阻二', resistance: 20 }], voltage: 6, switchClosed: true, ammeter: true },
];
function block(value) { return '```physics-diagram\n' + JSON.stringify(value) + '\n```\n'; }
function textOnly(parts) { return parts.filter((part) => part.kind === 'text').map((part) => part.text).join(''); }
function diagrams(parts) { return parts.filter((part) => part.kind === 'diagram'); }

describe('物理图示严格 schema', () => {
  for (const example of examples) {
    it(`${example.type}：典型场景可解析，原始数据不变`, () => {
      assert.equal(validatePhysicsDiagram(example), true);
      assert.deepEqual(parsePhysicsDiagram(JSON.stringify(example)), example);
    });
    it(`${example.type}：缺字段、多字段、错误版本均拒绝`, () => {
      for (const key of Object.keys(example)) {
        const missing = { ...example };
        delete missing[key];
        assert.equal(validatePhysicsDiagram(missing), false, key);
      }
      assert.equal(validatePhysicsDiagram({ ...example, svg: '<svg />' }), false);
      assert.equal(validatePhysicsDiagram({ ...example, version: 2 }), false);
    });
  }
  it('提示词中的四份示例都满足真正的校验器', () => {
    const jsons = PHYSICS_DIAGRAM_PROMPT.match(/^\{.*\}$/gm);
    assert.equal(jsons.length, 4);
    for (const json of jsons) assert.ok(parsePhysicsDiagram(json), json);
  });
  it('未知数值可为 null，不强行补出题目没有的数据', () => {
    assert.ok(validatePhysicsDiagram({ ...examples[0], amplitude: null, wavelength: null, phase: null }));
    assert.ok(validatePhysicsDiagram({ ...examples[2], incidenceAngle: null }));
    assert.ok(validatePhysicsDiagram({ ...examples[3], voltage: null, resistors: [{ label: '电阻', resistance: null }] }));
  });
  it('拒绝非对象、未知类型、非 JSON、过大载荷和脚本标记', () => {
    for (const value of [null, [], true, 4, 'wave', {}, { ...examples[0], type: 'svg' }, { ...examples[0], title: '<script>坏</script>' }, { ...examples[0], title: '标题\n注入' }, { ...examples[0], title: '无'.repeat(41) }]) {
      assert.equal(validatePhysicsDiagram(value), false);
    }
    for (const json of ['{', 'null', '[1]', '{"type":"wave",}', ' '.repeat(12001), '{"__proto__":{"bad":true}}']) assert.equal(parsePhysicsDiagram(json), null);
    assert.equal(parsePhysicsDiagram(null), null);
    assert.equal({}.bad, undefined);
  });
  it('拒绝字符串数值、非有限数值、负物理量和错误单位', () => {
    for (const value of [NaN, Infinity, -Infinity, 0, -2, 1e10, 1e-10, '2', 'null']) {
      assert.equal(validatePhysicsDiagram({ ...examples[0], amplitude: value }), false);
      assert.equal(validatePhysicsDiagram({ ...examples[3], voltage: value }), false);
    }
    assert.equal(validatePhysicsDiagram({ ...examples[0], positionUnit: 's' }), false);
    assert.equal(validatePhysicsDiagram({ ...examples[0], direction: 'up' }), false);
    assert.equal(validatePhysicsDiagram({ ...examples[0], phase: 361 }), false);
  });
  it('受力方向、范围和无摩擦场景严格校验', () => {
    assert.ok(validatePhysicsDiagram({ ...examples[1], friction: 'none' }));
    assert.ok(validatePhysicsDiagram({ ...examples[1], inclineAngle: 0, friction: 'down', frictionMagnitude: 2 }));
    assert.ok(validatePhysicsDiagram({ ...examples[1], inclineAngle: 60 }));
    assert.equal(validatePhysicsDiagram({ ...examples[1], friction: 'none', frictionMagnitude: 2 }), false);
    assert.equal(validatePhysicsDiagram({ ...examples[1], inclineAngle: 61 }), false);
    assert.equal(validatePhysicsDiagram({ ...examples[1], inclineAngle: null }), false);
    assert.equal(validatePhysicsDiagram({ ...examples[1], friction: 'left' }), false);
  });
  it('光路覆盖垂直入射和大角度边界，不接受透镜冒充反射图', () => {
    for (const incidenceAngle of [0, 80]) assert.ok(validatePhysicsDiagram({ ...examples[2], incidenceAngle }));
    for (const incidenceAngle of [-1, 81, '30']) assert.equal(validatePhysicsDiagram({ ...examples[2], incidenceAngle }), false);
    assert.equal(validatePhysicsDiagram({ ...examples[2], scenario: 'lens' }), false);
  });
  it('串并联电阻数量、布尔值和嵌套字段严格校验', () => {
    assert.ok(validatePhysicsDiagram({ ...examples[3], layout: 'parallel', switchClosed: false, ammeter: false }));
    assert.ok(validatePhysicsDiagram({ ...examples[3], resistors: [...examples[3].resistors, { label: '电阻三', resistance: 30 }] }));
    for (const resistors of [[], [null], [{ label: '电阻一', resistance: -1 }], [{ label: '电阻一', resistance: 10, x: 5 }], Array(4).fill(examples[3].resistors[0])]) {
      assert.equal(validatePhysicsDiagram({ ...examples[3], resistors }), false);
    }
    assert.equal(validatePhysicsDiagram({ ...examples[3], layout: 'parallel', resistors: [examples[3].resistors[0]] }), false);
    assert.equal(validatePhysicsDiagram({ ...examples[3], switchClosed: 'true' }), false);
    assert.equal(validatePhysicsDiagram({ ...examples[3], ammeter: 1 }), false);
  });
});

describe('图示围栏解析与流式输出', () => {
  it('前后正文、LaTeX 和多个图示均完整保留顺序', () => {
    const text = '先分析 \\vec{F}\n' + block(examples[1]) + '再画光路\n' + block(examples[2]) + '最后求解。';
    const parts = splitPhysicsDiagrams(text);
    assert.deepEqual(parts.map((part) => part.kind), ['text', 'diagram', 'text', 'diagram', 'text']);
    assert.equal(textOnly(parts), '先分析 \\vec{F}\n再画光路\n最后求解。');
    assert.equal(sanitizePhysicsDiagrams(text), text);
  });
  it('逐字符流式输入：闭合前不显示 JSON，闭合后只画一次', () => {
    const before = '讲解已经显示。\n';
    const diagram = block(examples[0]);
    for (let end = 0; end <= diagram.length; end++) {
      const parts = splitPhysicsDiagrams(before + diagram.slice(0, end), { streaming: true });
      assert.equal(textOnly(parts), before, `字符 ${end}`);
      assert.equal(diagrams(parts).length, end >= diagram.length - 1 ? 1 : 0, `字符 ${end}`);
    }
  });
  it('错误 JSON、错误 schema 和未闭合块隐藏，闭合块后的文字照常显示', () => {
    for (const invalid of ['```physics-diagram\n{坏 JSON}\n```\n', block({ ...examples[0], amplitude: '2' }), '```physics-diagram extra\n{}\n```\n']) {
      const text = '之前\n' + invalid + '之后';
      assert.equal(textOnly(splitPhysicsDiagrams(text)), '之前\n之后');
      assert.equal(sanitizePhysicsDiagrams(text), '之前\n之后');
    }
    assert.equal(sanitizePhysicsDiagrams('之前\n```physics-diagram\n{"version":1'), '之前\n');
  });
  it('支持 CRLF、缩进和较长围栏；JSON 字符串里的反引号不会闭合', () => {
    const text = block({ ...examples[0], title: '波形里的 ``` 标记' }).replaceAll('\n', '\r\n');
    assert.equal(diagrams(splitPhysicsDiagrams(text)).length, 1);
    assert.equal(diagrams(splitPhysicsDiagrams('  ````physics-diagram\n' + JSON.stringify(examples[0]) + '\n  ````')).length, 1);
    assert.equal(diagrams(splitPhysicsDiagrams(block(examples[0]).replaceAll('```', '~~~'))).length, 1);
  });
  it('普通文字、公式和普通代码块里的图示示例不被吞掉', () => {
    for (const text of ['没有图示，只有公式 \\frac{1}{2}。', '```json\n{"value":1}\n```\n', '````markdown\n' + block(examples[0]) + '````\n', '未闭合代码块\n```js\nconst value = 1;']) {
      assert.equal(textOnly(splitPhysicsDiagrams(text)), text);
      assert.equal(sanitizePhysicsDiagrams(text), text);
    }
  });
  it('单个坏块不影响后续好块，数量和载荷限制不影响正文', () => {
    const text = block({ type: 'bad' }) + examples.map(block).join('') + '后续正文';
    assert.equal(diagrams(splitPhysicsDiagrams(text)).length, 4);
    const many = Array(10).fill(block(examples[0])).join('') + '结束';
    assert.equal(diagrams(splitPhysicsDiagrams(many)).length, 8);
    assert.equal(textOnly(splitPhysicsDiagrams(many)), '结束');
    assert.equal(sanitizePhysicsDiagrams('```physics-diagram\n' + ' '.repeat(12001) + '\n```\n正文'), '正文');
  });
});

describe('json 围栏兜底（2026-12-07 用户手机实测：glm-4v-flash 写 ```json 导致图不显示）', () => {
  // 截图里的原样：6V 电源、2Ω＋4Ω 串联，模型写了“图示：”后接 ```json 围栏。
  const userCircuit = { version: 1, type: 'circuit', title: '串联电路', layout: 'series', resistors: [{ label: '电阻一', resistance: 2 }, { label: '电阻二', resistance: 4 }], voltage: 6, switchClosed: true, ammeter: false };
  const userAnswer = '串联电路中，电流相同，总电阻为各个电阻之和。电路图可以这样绘制：\n图示：\n```json\n' + JSON.stringify(userCircuit) + '\n```\n';
  it('用户实测原样：json 围栏里的合法电路图渲染成图，不显示 JSON 原文', () => {
    const parts = splitPhysicsDiagrams(userAnswer);
    assert.equal(diagrams(parts).length, 1);
    assert.deepEqual(diagrams(parts)[0].diagram, userCircuit);
    assert.equal(textOnly(parts), '串联电路中，电流相同，总电阻为各个电阻之和。电路图可以这样绘制：\n图示：\n');
    // 后端存档时归一化成 physics-diagram 围栏，历史回放走主路径。
    assert.equal(sanitizePhysicsDiagrams(userAnswer), '串联电路中，电流相同，总电阻为各个电阻之和。电路图可以这样绘制：\n图示：\n```physics-diagram\n' + JSON.stringify(userCircuit) + '\n```\n');
  });
  it('四种图都可走 json 围栏；流式闭合后同样成图', () => {
    for (const example of examples) {
      const text = '```json\n' + JSON.stringify(example) + '\n```\n';
      assert.equal(diagrams(splitPhysicsDiagrams(text)).length, 1, example.type);
      assert.equal(diagrams(splitPhysicsDiagrams(text, { streaming: true })).length, 1, example.type);
    }
  });
  it('流式未闭合的 json 图示不提前画；普通 json 代码块保持原样', () => {
    const partial = '之前\n```json\n' + JSON.stringify(userCircuit);
    assert.equal(diagrams(splitPhysicsDiagrams(partial, { streaming: true })).length, 0);
    const plain = '```json\n{"value":1}\n```\n';
    assert.equal(textOnly(splitPhysicsDiagrams(plain)), plain);
    assert.equal(sanitizePhysicsDiagrams(plain), plain);
  });
  it('json 围栏里图示形状但校验不过的隐藏，不显示 JSON 原文', () => {
    const text = '之前\n```json\n' + JSON.stringify({ ...examples[0], amplitude: '2' }) + '\n```\n之后';
    assert.equal(textOnly(splitPhysicsDiagrams(text)), '之前\n之后');
    assert.equal(sanitizePhysicsDiagrams(text), '之前\n之后');
  });
  it('GPT 诊断补的第五条泄漏路径：闭合 json 围栏里非法 JSON（尾逗号）但带图示 type 的隐藏；非图示非法 JSON 保持原样', () => {
    const badWave = '{"version":1,"type":"wave","title":"简谐波",}';
    const text = '之前\n```json\n' + badWave + '\n```\n之后';
    assert.equal(textOnly(splitPhysicsDiagrams(text)), '之前\n之后');
    assert.equal(sanitizePhysicsDiagrams(text), '之前\n之后');
    // 裸写非法 JSON 带图示 type 同样隐藏
    assert.equal(textOnly(splitPhysicsDiagrams('之前\n' + badWave + '\n之后')), '之前\n之后');
    // 对照：非法 JSON 但不是图示（type 不在四种图示里），保持原样当正文
    const badOther = '```json\n{"type":"config","value":1,}\n```\n';
    assert.equal(textOnly(splitPhysicsDiagrams(badOther)), badOther);
    assert.equal(sanitizePhysicsDiagrams(badOther), badOther);
  });
  it('提示词明确禁止 json 围栏并给出后果，四份示例仍为 4 个', () => {
    assert.match(PHYSICS_DIAGRAM_PROMPT, /绝不能写 json/);
    assert.match(PHYSICS_DIAGRAM_PROMPT, /```json.*不显示/);
    assert.equal(PHYSICS_DIAGRAM_PROMPT.match(/^\{.*\}$/gm).length, 4);
  });
});

describe('数组与裸写 JSON（2026-12-07 22:57 用户手机实测：四张图写成一个 ```json 数组，只显示原文）', () => {
  // 用户原样回答（消息 264）：一个 ```json 围栏里是 4 张图的 JSON 数组。
  const userFour = [
    { version: 1, type: 'wave', title: '简谐横波波形', amplitude: 2, wavelength: 80, displacementUnit: 'cm', positionUnit: 'cm', direction: 'right', phase: null },
    { version: 1, type: 'force', title: '斜面物体受力', inclineAngle: 30, friction: 'none', gravity: 20, normal: null, frictionMagnitude: null },
    { version: 1, type: 'ray', title: '平面镜反射光路', scenario: 'plane-mirror', incidenceAngle: 30 },
    { version: 1, type: 'circuit', title: '串联电路', layout: 'series', resistors: [{ label: '电阻一', resistance: 2 }, { label: '电阻二', resistance: 4 }], voltage: 6, switchClosed: true, ammeter: false },
  ];
  const userAnswer264 = '```json\n' + JSON.stringify(userFour, null, 4) + '\n```\n';
  it('用户实测原样：json 数组围栏拆成四张图，不显示 JSON 原文', () => {
    const parts = splitPhysicsDiagrams(userAnswer264);
    assert.equal(diagrams(parts).length, 4);
    assert.deepEqual(diagrams(parts).map((part) => part.diagram.type), ['wave', 'force', 'ray', 'circuit']);
    assert.deepEqual(diagrams(parts).map((part) => part.diagram), userFour);
    assert.equal(textOnly(parts), '');
    assert.equal(sanitizePhysicsDiagrams(userAnswer264), userFour.map((value) => '```physics-diagram\n' + JSON.stringify(value) + '\n```\n').join(''));
    // 存档归一化后重放仍是四张图。
    assert.equal(diagrams(splitPhysicsDiagrams(sanitizePhysicsDiagrams(userAnswer264))).length, 4);
  });
  it('数组里坏元素隐藏、好元素照常画；没有图示对象的数组保持原样', () => {
    const mixed = '之前\n```json\n' + JSON.stringify([userFour[0], { ...userFour[1], inclineAngle: 61 }, userFour[3]]) + '\n```\n之后';
    assert.equal(diagrams(splitPhysicsDiagrams(mixed)).length, 2);
    assert.equal(textOnly(splitPhysicsDiagrams(mixed)), '之前\n之后');
    const plain = '```json\n' + JSON.stringify([{ value: 1 }, { value: 2 }]) + '\n```\n';
    assert.equal(textOnly(splitPhysicsDiagrams(plain)), plain);
    assert.equal(sanitizePhysicsDiagrams(plain), plain);
  });
  it('physics-diagram 围栏里写数组同样拆；紧凑数组也一样', () => {
    const text = '```physics-diagram\n' + JSON.stringify([userFour[1], userFour[2]]) + '\n```\n';
    assert.equal(diagrams(splitPhysicsDiagrams(text)).length, 2);
    assert.equal(diagrams(splitPhysicsDiagrams('```json\n' + JSON.stringify(userFour) + '\n```\n')).length, 4);
  });
  it('正文里裸写单个图示 JSON 也画；裸写数组也拆', () => {
    const single = '受力分析如下：\n' + JSON.stringify(userFour[1]) + '\n如图所示。';
    const parts = splitPhysicsDiagrams(single);
    assert.equal(diagrams(parts).length, 1);
    assert.deepEqual(diagrams(parts)[0].diagram, userFour[1]);
    assert.equal(textOnly(parts), '受力分析如下：\n如图所示。');
    assert.equal(sanitizePhysicsDiagrams(single), '受力分析如下：\n```physics-diagram\n' + JSON.stringify(userFour[1]) + '\n```\n如图所示。');
    const array = '四张图：\n' + JSON.stringify([userFour[0], userFour[2]]) + '\n完。';
    assert.equal(diagrams(splitPhysicsDiagrams(array)).length, 2);
    assert.equal(textOnly(splitPhysicsDiagrams(array)), '四张图：\n完。');
  });
  it('裸写但校验不过的图示隐藏；裸写的非图示 JSON 保持原样', () => {
    const bad = '之前\n' + JSON.stringify({ ...userFour[1], inclineAngle: 61 }) + '\n之后';
    assert.equal(textOnly(splitPhysicsDiagrams(bad)), '之前\n之后');
    assert.equal(sanitizePhysicsDiagrams(bad), '之前\n之后');
    const plain = '数据：{"value":1} 结束';
    assert.equal(textOnly(splitPhysicsDiagrams(plain)), plain);
    assert.equal(sanitizePhysicsDiagrams(plain), plain);
  });
  it('裸 JSON 在普通代码块里不画；多图也要遵守 8 幅上限', () => {
    const inCode = '```js\nconst d = ' + JSON.stringify(userFour[1]) + ';\n```\n';
    assert.equal(diagrams(splitPhysicsDiagrams(inCode)).length, 0);
    assert.equal(textOnly(splitPhysicsDiagrams(inCode)), inCode);
    const many = '```json\n' + JSON.stringify(Array(10).fill(userFour[0])) + '\n```\n结束';
    assert.equal(diagrams(splitPhysicsDiagrams(many)).length, 8);
    assert.equal(textOnly(splitPhysicsDiagrams(many)), '结束');
    const manyBare = Array(10).fill(JSON.stringify(userFour[0])).join('\n') + '\n结束';
    assert.equal(diagrams(splitPhysicsDiagrams(manyBare)).length, 8);
  });
  it('流式：末尾未写完的裸 JSON 先隐藏，写完才画', () => {
    const partial = '讲解：\n' + JSON.stringify(userFour[1]).slice(0, 60);
    assert.equal(diagrams(splitPhysicsDiagrams(partial, { streaming: true })).length, 0);
    assert.equal(textOnly(splitPhysicsDiagrams(partial, { streaming: true })), '讲解：\n');
    const complete = '讲解：\n' + JSON.stringify(userFour[1]) + '\n完。';
    assert.equal(diagrams(splitPhysicsDiagrams(complete, { streaming: true })).length, 1);
    assert.equal(textOnly(splitPhysicsDiagrams(complete, { streaming: true })), '讲解：\n完。');
  });
  it('提示词禁止 JSON 数组，多张图各用一个围栏', () => {
    assert.match(PHYSICS_DIAGRAM_PROMPT, /不要输出 JSON 数组/);
    assert.match(PHYSICS_DIAGRAM_PROMPT, /单独一个围栏/);
    assert.equal(PHYSICS_DIAGRAM_PROMPT.match(/^\{.*\}$/gm).length, 4);
  });
});

describe('双开围栏与缩进围栏（2026-12-07 23:16 用户手机实测：消息 272，四张图都写了两遍开围栏还缩进，只画出两张）', () => {
  // 用户原样结构：每张图都是 5 空格缩进的 ```physics-diagram 连写两次，JSON 后
  // 是顶格 ``` 闭围栏、空行、再一个 5 空格缩进的 ```。旧解析只认 0—3 空格，
  // 开围栏没认出来，顶格 ``` 反而配成普通代码块，把下一张图的 JSON 吞掉。
  const userFour = [
    { version: 1, type: 'wave', title: '简谐波波形', amplitude: 2, wavelength: 80, displacementUnit: 'cm', positionUnit: 'cm', direction: 'right', phase: 0 },
    { version: 1, type: 'force', title: '斜面物体受力', inclineAngle: 30, friction: 'none', gravity: 20, normal: null, frictionMagnitude: null },
    { version: 1, type: 'ray', title: '平面镜反射光路', scenario: 'plane-mirror', incidenceAngle: 30 },
    { version: 1, type: 'circuit', title: '串联电路', layout: 'series', resistors: [{ label: '电阻一', resistance: 2 }, { label: '电阻二', resistance: 4 }], voltage: 6, switchClosed: true, ammeter: false },
  ];
  function indentedDoubleBlock(value) {
    return '     ```physics-diagram\n     ```physics-diagram\n' + JSON.stringify(value) + '\n```\n\n     ```\n';
  }
  it('用户实测原样结构：四张图全画出，正文不漏围栏标记、不漏 JSON', () => {
    const text = '1. **波形图**\n   - 图像如下：\n' + indentedDoubleBlock(userFour[0])
      + '2. **受力图**\n   - 图像如下：\n' + indentedDoubleBlock(userFour[1])
      + '3. **光路图**\n   - 光路图如下：\n' + indentedDoubleBlock(userFour[2])
      + '4. **电路图**\n   - 电路图如下：\n' + indentedDoubleBlock(userFour[3])
      + '\n请根据以上图像进行验证和调整。';
    const parts = splitPhysicsDiagrams(text);
    assert.equal(diagrams(parts).length, 4);
    assert.deepEqual(diagrams(parts).map((part) => part.diagram.type), ['wave', 'force', 'ray', 'circuit']);
    assert.deepEqual(diagrams(parts).map((part) => part.diagram), userFour);
    const only = textOnly(parts);
    assert.equal(only.includes('```'), false);
    assert.equal(only.includes('"version"'), false);
    assert.equal(only, '1. **波形图**\n   - 图像如下：\n2. **受力图**\n   - 图像如下：\n3. **光路图**\n   - 光路图如下：\n4. **电路图**\n   - 电路图如下：\n\n请根据以上图像进行验证和调整。');
    const expected = '1. **波形图**\n   - 图像如下：\n' + block(userFour[0])
      + '2. **受力图**\n   - 图像如下：\n' + block(userFour[1])
      + '3. **光路图**\n   - 光路图如下：\n' + block(userFour[2])
      + '4. **电路图**\n   - 电路图如下：\n' + block(userFour[3])
      + '\n请根据以上图像进行验证和调整。';
    assert.equal(sanitizePhysicsDiagrams(text), expected);
    assert.equal(diagrams(splitPhysicsDiagrams(sanitizePhysicsDiagrams(text))).length, 4);
  });
  it('顶格双开围栏也画；存档归一化成单个围栏', () => {
    const text = '电路图如下：\n```physics-diagram\n```physics-diagram\n' + JSON.stringify(userFour[3]) + '\n```\n';
    assert.equal(diagrams(splitPhysicsDiagrams(text)).length, 1);
    assert.equal(textOnly(splitPhysicsDiagrams(text)), '电路图如下：\n');
    assert.equal(sanitizePhysicsDiagrams(text), '电路图如下：\n' + block(userFour[3]));
  });
  it('缩进开围栏、缩进闭围栏都认；json 围栏双开和缩进开围栏也一样', () => {
    const indented = '  ```physics-diagram\n' + JSON.stringify(userFour[0]) + '\n  ```\n';
    assert.equal(diagrams(splitPhysicsDiagrams(indented)).length, 1);
    assert.equal(textOnly(splitPhysicsDiagrams(indented)), '');
    const jsonDouble = '```json\n```json\n' + JSON.stringify(userFour[3]) + '\n```\n';
    assert.equal(diagrams(splitPhysicsDiagrams(jsonDouble)).length, 1);
    assert.equal(textOnly(splitPhysicsDiagrams(jsonDouble)), '');
    const jsonIndented = '     ```json\n' + JSON.stringify(userFour[3]) + '\n```\n';
    assert.equal(diagrams(splitPhysicsDiagrams(jsonIndented)).length, 1);
    assert.equal(textOnly(splitPhysicsDiagrams(jsonIndented)), '');
  });
  it('带参数的错误开头仍隐藏，不被去重逻辑洗成有效图示', () => {
    const text = '之前\n```physics-diagram extra\n' + JSON.stringify(userFour[0]) + '\n```\n之后';
    assert.equal(diagrams(splitPhysicsDiagrams(text)).length, 0);
    assert.equal(textOnly(splitPhysicsDiagrams(text)), '之前\n之后');
    assert.equal(sanitizePhysicsDiagrams(text), '之前\n之后');
  });
  it('提示词要求开围栏只写一次', () => {
    assert.match(PHYSICS_DIAGRAM_PROMPT, /开围栏只写一次/);
    assert.equal(PHYSICS_DIAGRAM_PROMPT.match(/^\{.*\}$/gm).length, 4);
  });
});

describe('所有问答线路的图示提示词与最终答案校验', () => {
  const routes = [
    { name: 'DeepSeek', model: 'deepseek' },
    { name: 'OpenAI', model: 'openai' },
    { name: 'Gemini', model: 'gemini' },
    { name: '内置智谱兼容线路', model: 'custom', endpoint: 'https://8.8.8.8/v4' },
    { name: 'Ollama', model: 'custom', endpoint: 'http://localhost:11434' },
  ];
  for (const route of routes) for (const streaming of [false, true]) {
    it(`${route.name} ${streaming ? '流式' : '普通'}：协议进入 system，坏块不会进入最终存档答案`, async () => {
      const originalFetch = global.fetch;
      const valid = block(examples[2]);
      const source = '前文\n' + valid + block({ ...examples[0], amplitude: -1 }) + '后文';
      let request;
      global.fetch = async (_url, options) => {
        request = JSON.parse(options.body);
        const result = { choices: [{ message: { content: source }, delta: { content: source } }], candidates: [{ content: { parts: [{ text: source }] } }], message: { content: source }, done: false };
        // Ollama NDJSON 真协议以 done:true 行收尾（同 SSE 的 [DONE]）；
        // 只发 done:false 就 EOF 是断流，pumpSseStream 会判一时性中断。
        const body = streaming ? (request.stream && route.name === 'Ollama' ? JSON.stringify(result) + '\n' + JSON.stringify({ message: { content: '' }, done: true, done_reason: 'stop' }) + '\n' : `data: ${JSON.stringify(result)}\n\ndata: [DONE]\n\n`) : JSON.stringify(result);
        return new Response(body, { status: 200 });
      };
      try {
        const tokens = [];
        const options = { ...route, question: '请分析平面镜反射', aiKey: 'test-only-key', historyMsgs: [{ role: 'user', content: '上一问' }], onToken: (token) => tokens.push(token) };
        const result = await (streaming ? askStream(options) : ask(options));
        const system = request.messages ? request.messages[0].content : request.systemInstruction.parts[0].text;
        assert.ok(system.includes(PHYSICS_DIAGRAM_PROMPT));
        assert.equal(system.split('【物理图示协议 v1】').length, 2);
        if (route.name === 'Gemini') assert.match(system, /数学公式不要用 LaTeX/);
        else assert.match(system, /公式一律用 LaTeX/);
        assert.equal(result.answer, '前文\n' + valid + '后文');
        if (streaming) {
          assert.equal(tokens.join(''), source);
          assert.equal(diagrams(splitPhysicsDiagrams(tokens.join(''), { streaming: true })).length, 1);
        }
      } finally {
        global.fetch = originalFetch;
      }
    });
  }
});
