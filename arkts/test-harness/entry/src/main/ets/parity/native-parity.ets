import { compileProjectJson } from '../compiler/project/compile';
import {
  NativeParityCase, NativeParityRecord, chunkUtf16, nativeParityCases,
  serializeNativeParityRecord, NATIVE_PARITY_SUITE_VERSION
} from './native-parity-cases';

const CHUNK_SIZE: number = 1500;
let tokenCounter: number = 0;

export function createNativeParityToken(): string {
  tokenCounter = tokenCounter + 1;
  return Date.now().toString(36) + '-' + tokenCounter.toString(36);
}

export function runNativeParitySuite(token: string): string[] {
  const cases: NativeParityCase[] = nativeParityCases();
  const lines: string[] = [];
  let sequence: number = 0;
  console.log('DEAL-SUITE-BEGIN|' + token + '|' + NATIVE_PARITY_SUITE_VERSION
    + '|' + cases.length.toString());
  for (let i = 0; i < cases.length; i++) {
    const item = cases[i];
    const record = new NativeParityRecord(item.id, item.command,
      compileProjectJson(item.inputJson));
    const line = serializeNativeParityRecord(record);
    lines.push(line);
    const chunks = chunkUtf16(line, CHUNK_SIZE);
    for (let j = 0; j < chunks.length; j++) {
      const chunk = chunks[j];
      console.log('DEAL-SUITE-CHUNK|' + token + '|' + i.toString()
        + '|' + j.toString() + '|' + sequence.toString()
        + '|' + chunk.length.toString() + '|' + chunk);
      sequence = sequence + 1;
    }
  }
  console.log('DEAL-SUITE-END|' + token + '|' + NATIVE_PARITY_SUITE_VERSION
    + '|' + cases.length.toString() + '|' + lines.length.toString()
    + '|' + sequence.toString());
  return lines;
}
