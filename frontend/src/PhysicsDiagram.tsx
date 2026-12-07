/*
 * 物理图示 JSON schema v1（严格对象，下面所有字段必填，不允许额外字段）：
 * 公共字段：version: 1；type: wave | force | ray | circuit；title: 中文标题（1—40 字）。
 * wave: { version:1, type:"wave", title, amplitude:number|null, wavelength:number|null,
 *   displacementUnit:"m"|"cm"|"mm", positionUnit:"m"|"cm"|"mm",
 *   direction:"left"|"right", phase:number|null }
 *   正弦波 y=A*sin(2πx/λ+phase)，phase 用度（-360—360）；null 表示相位未知，仅作示意。
 * force: { version:1, type:"force", title, inclineAngle:number, friction:"up"|"down"|"none",
 *   gravity:number|null, normal:number|null, frictionMagnitude:number|null }
 *   斜面向右升高，倾角 0—60 度；力的单位固定 N，方向 up/down 均相对斜面；无摩擦时大小为 null。
 * ray: { version:1, type:"ray", title, scenario:"plane-mirror", incidenceAngle:number|null }
 *   入射角相对法线，范围 0—80 度；null 只示意，不显示虚构角度，反射角自动等于入射角。
 * circuit: { version:1, type:"circuit", title, layout:"series"|"parallel",
 *   resistors:[{label:string, resistance:number|null}], voltage:number|null,
 *   switchClosed:boolean, ammeter:boolean }
 *   串联 1—3 个电阻，并联 2—3 个；电阻 label 为中文（1—12 字），电阻单位欧姆、电压单位 V。
 * 所有正物理量范围 1e-9—1e9，null 表示未给定，不补造数据。精确校验与围栏解析在
 * shared/physicsDiagram.mjs，前后端共用；图示块为独占行的 ```physics-diagram + JSON + ```。
 * 兜底：模型误写成 ```json 围栏时，里面是合法图示 JSON 也渲染成图（2026-12-07 实测）。
 */
import { useId, type ReactNode } from 'react'
import { renderMathHtml } from './math'
import type { PhysicsDiagramSpec, WaveDiagram, ForceDiagram, RayDiagram, CircuitDiagram } from '../../shared/physicsDiagram.mjs'

export { splitPhysicsDiagrams } from '../../shared/physicsDiagram.mjs'

function radians(degrees: number) { return degrees * Math.PI / 180 }

// 图中文字只用中文；数值、专业单位和公式沿用现有 KaTeX，不自行转换数学符号。
function Formula({ source }: { source: string }) {
  const html = renderMathHtml(source)
  return html ? <span dangerouslySetInnerHTML={{ __html: html }} /> : <span>{source}</span>
}

function quantity(value: number | null, unit: string) {
  if (value === null) return '未给定'
  const [mantissa, exponent] = String(value).split('e')
  const numeric = exponent ? `${mantissa}\\times 10^{${Number(exponent)}}` : mantissa
  return <Formula source={`${numeric}\\,${unit}`} />
}

function Arrow({ x1, y1, x2, y2, tone = 'primary', both = false }: {
  x1: number; y1: number; x2: number; y2: number; tone?: string; both?: boolean
}) {
  const angle = Math.atan2(y2 - y1, x2 - x1)
  function head(x: number, y: number, direction: number) {
    const left = direction + Math.PI * .84
    const right = direction - Math.PI * .84
    return `${x + 9 * Math.cos(left)},${y + 9 * Math.sin(left)} ${x},${y} ${x + 9 * Math.cos(right)},${y + 9 * Math.sin(right)}`
  }
  return <g className={`pd-${tone}`}>
    <line x1={x1} y1={y1} x2={x2} y2={y2} />
    <polyline points={head(x2, y2, angle)} />
    {both && <polyline points={head(x1, y1, angle + Math.PI)} />}
  </g>
}

function Wave({ spec }: { spec: WaveDiagram }) {
  const phase = radians(spec.phase ?? 0)
  const path = Array.from({ length: 321 }, (_, index) => {
    const horizontal = index / 320
    return `${index ? 'L' : 'M'}${55 + horizontal * 360},${170 - 70 * Math.sin(horizontal * 4 * Math.PI + phase)}`
  }).join(' ')
  const crest = ((Math.PI / 2 - phase) % (2 * Math.PI) + 2 * Math.PI) % (2 * Math.PI)
  const crestX = 55 + crest / (2 * Math.PI) * 180
  return <>
    <Arrow x1={40} y1={170} x2={443} y2={170} tone="muted" />
    <Arrow x1={55} y1={262} x2={55} y2={58} tone="muted" />
    <text x={422} y={197}>位置</text><text x={20} y={40}>位移</text>
    <text x={32} y={192}>零</text>
    <path className="pd-primary" d={path} />
    <line className="pd-guide" x1={crestX} y1={170} x2={crestX} y2={100} />
    <Arrow x1={crestX + 14} y1={170} x2={crestX + 14} y2={100} both tone="secondary" />
    <text x={crestX + 25} y={141}>振幅</text>
    <line className="pd-guide" x1={crestX} y1={252} x2={crestX} y2={285} />
    <line className="pd-guide" x1={crestX + 180} y1={252} x2={crestX + 180} y2={285} />
    <Arrow x1={crestX} y1={275} x2={crestX + 180} y2={275} both tone="secondary" />
    <text x={crestX + 90} y={305} textAnchor="middle">一个波长</text>
    <Arrow x1={spec.direction === 'right' ? 312 : 417} y1={50} x2={spec.direction === 'right' ? 417 : 312} y2={50} />
    <text x={364} y={30} textAnchor="middle">传播方向</text>
  </>
}

function Force({ spec }: { spec: ForceDiagram }) {
  const angle = radians(spec.inclineAngle)
  const cosine = Math.cos(angle)
  const sine = Math.sin(angle)
  const centerX = 243 - 21 * sine
  const centerY = 196 - 21 * cosine
  const leftX = 243 - 130 * cosine
  const leftY = 196 + 130 * sine
  const rightX = 243 + 130 * cosine
  const rightY = 196 - 130 * sine
  const frictionSign = spec.friction === 'up' ? 1 : -1
  const normalX = centerX - 105 * sine
  const normalY = centerY - 105 * cosine
  const frictionX = centerX + frictionSign * 112 * cosine
  const frictionY = centerY - frictionSign * 112 * sine
  return <>
    <path className="pd-surface" d={`M${leftX},${leftY} L${rightX},${rightY} L${rightX},${leftY} Z`} />
    <line className="pd-ink" x1={leftX} y1={leftY} x2={rightX} y2={rightY} />
    <line className="pd-guide" x1={leftX} y1={leftY} x2={leftX + 90} y2={leftY} />
    {spec.inclineAngle > 0 && <path className="pd-secondary" d={`M${leftX + 48},${leftY} A48,48 0 0 0 ${leftX + 48 * cosine},${leftY - 48 * sine}`} />}
    <text x={leftX + 70} y={Math.min(leftY + 23, 330)}>倾角</text>
    <rect className="pd-object" x={-29} y={-21} width={58} height={42} rx={3}
      transform={`translate(${centerX} ${centerY}) rotate(${-spec.inclineAngle})`} />
    <Arrow x1={centerX} y1={centerY} x2={centerX} y2={centerY + 108} tone="warm" />
    <text x={centerX + 12} y={centerY + 104}>重力</text>
    <Arrow x1={centerX} y1={centerY} x2={normalX} y2={normalY} />
    <text x={normalX - 8} y={normalY - 14} textAnchor="middle">支持力</text>
    {spec.friction !== 'none' && <>
      <Arrow x1={centerX} y1={centerY} x2={frictionX} y2={frictionY} tone="secondary" />
      <text x={frictionX + (frictionSign > 0 ? 12 : -12)} y={frictionY + 7}
        textAnchor={frictionSign > 0 ? 'start' : 'end'}>摩擦力</text>
    </>}
    <circle className="pd-origin" cx={centerX} cy={centerY} r={3} />
  </>
}

function Ray({ spec }: { spec: RayDiagram }) {
  const angle = radians(spec.incidenceAngle ?? 40)
  const sine = Math.sin(angle)
  const cosine = Math.cos(angle)
  const centerX = 240
  const mirrorY = 260
  return <>
    <line className="pd-ink" x1={28} y1={mirrorY} x2={452} y2={mirrorY} />
    {Array.from({ length: 22 }, (_, index) => <line key={index} className="pd-muted"
      x1={30 + index * 20} y1={mirrorY} x2={20 + index * 20} y2={mirrorY + 15} />)}
    <text x={377} y={309}>平面镜</text>
    <line className="pd-guide" x1={centerX} y1={35} x2={centerX} y2={mirrorY + 20} />
    <text x={centerX + 14} y={38}>法线</text>
    <line className="pd-primary" x1={centerX - 185 * sine} y1={mirrorY - 185 * cosine} x2={centerX} y2={mirrorY} />
    <Arrow x1={centerX - 145 * sine} y1={mirrorY - 145 * cosine} x2={centerX - 100 * sine} y2={mirrorY - 100 * cosine} />
    <line className="pd-secondary" x1={centerX} y1={mirrorY} x2={centerX + 185 * sine} y2={mirrorY - 185 * cosine} />
    <Arrow x1={centerX + 40 * sine} y1={mirrorY - 40 * cosine} x2={centerX + 85 * sine} y2={mirrorY - 85 * cosine} tone="secondary" />
    <text x={60} y={86}>入射光线</text><text x={340} y={86}>反射光线</text>
    {angle > 0 && <>
      <path className="pd-primary" d={`M${centerX - 53 * sine},${mirrorY - 53 * cosine} A53,53 0 0 1 ${centerX},${mirrorY - 53}`} />
      <path className="pd-secondary" d={`M${centerX},${mirrorY - 76} A76,76 0 0 1 ${centerX + 76 * sine},${mirrorY - 76 * cosine}`} />
    </>}
    <text x={centerX - 75} y={mirrorY - 22} textAnchor="end">入射角</text>
    <text x={centerX + 75} y={mirrorY - 22}>反射角</text>
  </>
}

function Resistor({ x, y, label }: { x: number; y: number; label: string }) {
  const characters = Array.from(label)
  const rows = characters.length > 6 ? [characters.slice(0, 6).join(''), characters.slice(6).join('')] : [label]
  return <g>
    <rect className="pd-component" x={x - 26} y={y - 11} width={52} height={22} />
    <text className="pd-resistor-label" x={x} y={y - (rows.length > 1 ? 43 : 25)} textAnchor="middle">
      {rows.map((row, index) => <tspan key={index} x={x} dy={index ? 16 : 0}>{row}</tspan>)}
    </text>
  </g>
}

function Circuit({ spec }: { spec: CircuitDiagram }) {
  const left = 50
  const right = 430
  const top = 85
  const bottom = 275
  const positions = spec.resistors.map((_, index) => left + (right - left) * (index + 1) / (spec.resistors.length + 1))
  return <>
    <path className="pd-ink" d={`M${left},${top} H140 M196,${top} H${spec.ammeter ? 287 : right} ${spec.ammeter ? `M333,${top} H${right}` : ''} V${bottom} ${spec.layout === 'parallel' ? `H${left}` : ''} M${left},185 V${bottom} M${left},${top} V135`} />
    <circle className="pd-contact" cx={140} cy={top} r={3} /><circle className="pd-contact" cx={196} cy={top} r={3} />
    <line className="pd-ink" x1={140} y1={top} x2={spec.switchClosed ? 196 : 178} y2={spec.switchClosed ? top : top - 25} />
    <text x={168} y={40} textAnchor="middle">开关{spec.switchClosed ? '闭合' : '断开'}</text>
    {spec.ammeter && <>
      <circle className="pd-component" cx={310} cy={top} r={23} />
      <text className="pd-meter" x={310} y={top + 7} textAnchor="middle">A</text>
      <text x={310} y={43} textAnchor="middle">电流表</text>
    </>}
    <line className="pd-ink" x1={left - 23} y1={135} x2={left + 23} y2={135} />
    <line className="pd-ink" x1={left - 12} y1={185} x2={left + 12} y2={185} />
    <text x={left + 30} y={140}>＋</text><text x={left + 30} y={190}>−</text>
    <text x={left + 35} y={165}>电源</text>
    {spec.layout === 'series' ? <>
      {positions.map((horizontal, index) => <g key={index}>
        {index === 0 && <line className="pd-ink" x1={left} y1={bottom} x2={horizontal - 26} y2={bottom} />}
        {index > 0 && <line className="pd-ink" x1={positions[index - 1] + 26} y1={bottom} x2={horizontal - 26} y2={bottom} />}
        <Resistor x={horizontal} y={bottom} label={spec.resistors[index].label} />
        {index === positions.length - 1 && <line className="pd-ink" x1={horizontal + 26} y1={bottom} x2={right} y2={bottom} />}
      </g>)}
    </> : spec.resistors.map((item, index) => {
      const horizontal = left + (right - left) * (index + 1) / (spec.resistors.length + 1)
      return <g key={index}>
        <line className="pd-ink" x1={horizontal} y1={top} x2={horizontal} y2={149} />
        <line className="pd-ink" x1={horizontal} y1={201} x2={horizontal} y2={bottom} />
        <Resistor x={horizontal} y={175} label={item.label} />
        <circle className="pd-origin" cx={horizontal} cy={top} r={3} /><circle className="pd-origin" cx={horizontal} cy={bottom} r={3} />
      </g>
    })}
  </>
}

function Details({ spec }: { spec: PhysicsDiagramSpec }) {
  switch (spec.type) {
    case 'wave': return <>
      <span>振幅：{quantity(spec.amplitude, `\\mathrm{${spec.displacementUnit}}`)}</span>
      <span>波长：{quantity(spec.wavelength, `\\mathrm{${spec.positionUnit}}`)}</span>
      <span>传播：向{spec.direction === 'right' ? '右' : '左'}</span>
      <span>初相位：{spec.phase === null ? '未给定，仅示意' : <Formula source={`${spec.phase}^\\circ`} />}</span>
    </>
    case 'force': return <>
      <span>倾角：<Formula source={`${spec.inclineAngle}^\\circ`} /></span>
      <span>重力：{quantity(spec.gravity, '\\mathrm{N}')}</span>
      <span>支持力：{quantity(spec.normal, '\\mathrm{N}')}</span>
      <span>摩擦力：{spec.friction === 'none' ? '无' : <>{spec.friction === 'up' ? '沿斜面向上' : '沿斜面向下'}，{quantity(spec.frictionMagnitude, '\\mathrm{N}')}</>}</span>
    </>
    case 'ray': return <>
      <span>入射角：{spec.incidenceAngle === null ? '未给定，仅示意' : <Formula source={`${spec.incidenceAngle}^\\circ`} />}</span>
      <span>反射角等于入射角{spec.incidenceAngle !== null && <>：<Formula source={`${spec.incidenceAngle}^\\circ`} /></>}</span>
      <span>两角均相对法线测量</span>
    </>
    case 'circuit': return <>
      <span>{spec.layout === 'series' ? '串联' : '并联'}；电源：{quantity(spec.voltage, '\\mathrm{V}')}</span>
      {spec.resistors.map((item, index) => <span key={index}>{item.label}：{quantity(item.resistance, '\\Omega')}</span>)}
      <span>开关{spec.switchClosed ? '闭合' : '断开'}{spec.ammeter ? '；电流表接在干路' : ''}</span>
    </>
  }
}

export default function PhysicsDiagram({ diagram }: { diagram: PhysicsDiagramSpec }) {
  const id = useId()
  let drawing: ReactNode
  switch (diagram.type) {
    case 'wave': drawing = <Wave spec={diagram} />; break
    case 'force': drawing = <Force spec={diagram} />; break
    case 'ray': drawing = <Ray spec={diagram} />; break
    case 'circuit': drawing = <Circuit spec={diagram} />; break
  }
  return <figure className="physics-diagram" aria-labelledby={`${id}-title`}>
    <figcaption id={`${id}-title`}>{diagram.title}</figcaption>
    <div className="physics-diagram-scroll" role="region" aria-label={`${diagram.title}，可左右滑动查看`} tabIndex={0}>
      <svg viewBox="0 0 480 350" role="img" aria-labelledby={`${id}-svg-title ${id}-description`}>
        <title id={`${id}-svg-title`}>{diagram.title}</title>
        <desc id={`${id}-description`}>物理示意图，具体物理量和方向见图下说明；图形不按数值比例绘制。</desc>
        {drawing}
      </svg>
    </div>
    <div className="physics-diagram-details"><Details spec={diagram} /></div>
    <div className="physics-diagram-note">示意图，不按数值比例；窄屏可左右滑动查看。</div>
  </figure>
}
