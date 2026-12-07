export type WaveDiagram = {
  version: 1; type: 'wave'; title: string;
  amplitude: number | null; wavelength: number | null;
  displacementUnit: 'm' | 'cm' | 'mm'; positionUnit: 'm' | 'cm' | 'mm';
  direction: 'left' | 'right'; phase: number | null;
}
export type ForceDiagram = {
  version: 1; type: 'force'; title: string; inclineAngle: number;
  friction: 'up' | 'down' | 'none'; gravity: number | null;
  normal: number | null; frictionMagnitude: number | null;
}
export type RayDiagram = {
  version: 1; type: 'ray'; title: string;
  scenario: 'plane-mirror'; incidenceAngle: number | null;
}
export type CircuitDiagram = {
  version: 1; type: 'circuit'; title: string; layout: 'series' | 'parallel';
  resistors: { label: string; resistance: number | null }[];
  voltage: number | null; switchClosed: boolean; ammeter: boolean;
}
export type PhysicsDiagramSpec = WaveDiagram | ForceDiagram | RayDiagram | CircuitDiagram
export type PhysicsDiagramPart = { kind: 'text'; text: string }
  | { kind: 'diagram'; diagram: PhysicsDiagramSpec; raw: string }
export function validatePhysicsDiagram(value: unknown): value is PhysicsDiagramSpec
export function parsePhysicsDiagram(json: string): PhysicsDiagramSpec | null
export function splitPhysicsDiagrams(text: string, options?: { streaming?: boolean }): PhysicsDiagramPart[]
export function sanitizePhysicsDiagrams(text: string): string
