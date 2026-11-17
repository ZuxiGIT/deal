// Compilation orchestrator — mirrors deal.module.CompilationOrchestrator for
// the js backend. Until the later phases land, the entry exposes the lexer
// through the deterministic dump contract (lexDump) and reports the milestone
// gap for full compiles.

import { CompileOptions } from './options';
import { CompilerDiagnostic } from './diagnostics/compiler-diagnostic';
import { DiagnosticRange, RangeOrigin } from './diagnostics/range';
import { CompilerDirective } from './lexer/compiler-directive';
import { LexResult } from './lexer/lex-result';
import { Lexer } from './lexer/lexer';
import { Token } from './lexer/token';

export function compile(options: CompileOptions): number {
  console.error('DEAL_ARKTS not implemented: the js-backend port has only the lexer phase yet (see arkts/MILESTONE.md)');
  console.error('entry=' + options.entryPath);
  return 2;
}

// One record per line, pipe-separated, with a minimal shared escaper so the
// JVM and ArkTS dumps are byte-identical. Backslash, pipe, CR and LF escape.
function escapeDump(text: string): string {
  let out = '';
  for (let i = 0; i < text.length; i++) {
    const c = text.charCodeAt(i);
    if (c === 0x5C) {
      out += '\\\\';
    } else if (c === 0x7C) {
      out += '\\|';
    } else if (c === 0x0A) {
      out += '\\n';
    } else if (c === 0x0D) {
      out += '\\r';
    } else {
      out += String.fromCharCode(c);
    }
  }
  return out;
}

function dumpRange(range: DiagnosticRange): string {
  return range.startLine + '|' + range.startColumn + '|' + range.endLine + '|'
    + range.endColumn + '|' + range.startScalarOffset + '|' + range.endScalarOffset
    + '|' + range.scalarLength + '|' + range.origin.name;
}

function dumpDiagnostic(d: CompilerDiagnostic): string[] {
  const lines: string[] = [];
  lines.push('D|' + d.severity + '|' + d.code + '|' + escapeDump(d.message) + '|' + dumpRange(d.range));
  for (let i = 0; i < d.notes.length; i++) {
    const note = d.notes[i];
    if (note.range === null) {
      lines.push('N|' + escapeDump(note.message) + '|-');
    } else {
      lines.push('N|' + escapeDump(note.message) + '|' + dumpRange(note.range as DiagnosticRange));
    }
  }
  return lines;
}

function dumpToken(t: Token): string {
  return 'T|' + t.type.name + '|' + escapeDump(t.lexeme) + '|' + t.line + '|' + t.column
    + '|' + t.length + '|' + t.startScalarOffset + '|' + t.scalarLength;
}

function dumpDirective(e: CompilerDirective): string {
  const directiveName = e.name;
  const name = directiveName === null ? '-' : directiveName.text;
  const anchorToken = e.declarationAnchorTokenIndex;
  const anchor = anchorToken === null ? '-' : String(anchorToken);
  return 'V|' + e.eventIndex + '|' + name + '|' + escapeDump(e.rawArgument) + '|'
    + escapeDump(e.trimmedArgument) + '|' + e.precedingNonCommentTokenCount + '|' + anchor;
}

// Deterministic lexer dump: one record per line; the JVM-side dump tool
// (test/LexerDumpMain.java) emits the identical shape for byte-parity checks.
export function lexDump(source: string, file: string): string {
  const lexer = new Lexer(source, file);
  const result: LexResult = lexer.tokenize();
  const lines: string[] = [];
  for (let i = 0; i < result.tokens.length; i++) {
    lines.push(dumpToken(result.tokens[i]));
  }
  for (let i = 0; i < result.diagnostics.length; i++) {
    const d = dumpDiagnostic(result.diagnostics[i]);
    for (let j = 0; j < d.length; j++) {
      lines.push(d[j]);
    }
  }
  for (let i = 0; i < result.directiveEvents.length; i++) {
    lines.push(dumpDirective(result.directiveEvents[i]));
  }
  return lines.join('\n');
}
