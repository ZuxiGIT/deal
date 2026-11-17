// DiagnosticCode — port of deal.diagnostics.DiagnosticCode (frontend E1xxx
// slice: the codes the lexer and parser emit). Extended per phase as the port
// grows; fromCode resolves the registered spelling or returns null.

export class DiagnosticCode {
  readonly code: string;
  readonly phase: string;
  readonly defaultMessage: string;

  constructor(code: string, phase: string, defaultMessage: string) {
    this.code = code;
    this.phase = phase;
    this.defaultMessage = defaultMessage;
  }

  static readonly E1001: DiagnosticCode = new DiagnosticCode('E1001', 'FRONTEND', 'Unrecognized character');
  static readonly E1002: DiagnosticCode = new DiagnosticCode('E1002', 'FRONTEND', 'Malformed number literal');
  static readonly E1003: DiagnosticCode = new DiagnosticCode('E1003', 'FRONTEND', 'Unterminated string literal');
  static readonly E1004: DiagnosticCode = new DiagnosticCode('E1004', 'FRONTEND', 'Unterminated multi-line comment');
  static readonly E1005: DiagnosticCode = new DiagnosticCode('E1005', 'FRONTEND', "Expected '{'");
  static readonly E1006: DiagnosticCode = new DiagnosticCode('E1006', 'FRONTEND', "Expected '}'");
  static readonly E1007: DiagnosticCode = new DiagnosticCode('E1007', 'FRONTEND', 'Expected identifier');
  static readonly E1008: DiagnosticCode = new DiagnosticCode('E1008', 'FRONTEND', "Expected ':'");
  static readonly E1009: DiagnosticCode = new DiagnosticCode('E1009', 'FRONTEND', "Expected '(' after function name");
  static readonly E1010: DiagnosticCode = new DiagnosticCode('E1010', 'FRONTEND', "Expected ')' after function parameters");
  static readonly E1011: DiagnosticCode = new DiagnosticCode('E1011', 'FRONTEND', "Expected ':' return type annotation");
  static readonly E1012: DiagnosticCode = new DiagnosticCode('E1012', 'FRONTEND', "Expected '{' for function body");
  static readonly E1013: DiagnosticCode = new DiagnosticCode('E1013', 'FRONTEND', "Expected '=' initializer");
  static readonly E1014: DiagnosticCode = new DiagnosticCode('E1014', 'FRONTEND', "Expected '(' after control-flow keyword");
  static readonly E1015: DiagnosticCode = new DiagnosticCode('E1015', 'FRONTEND', "Expected ')' after expression");
  static readonly E1016: DiagnosticCode = new DiagnosticCode('E1016', 'FRONTEND', "Expected 'if' or '{' after 'else'");
  static readonly E1017: DiagnosticCode = new DiagnosticCode('E1017', 'FRONTEND', 'Invalid for-loop header');
  static readonly E1018: DiagnosticCode = new DiagnosticCode('E1018', 'FRONTEND', "Expected ';' after for-loop clause");
  static readonly E1019: DiagnosticCode = new DiagnosticCode('E1019', 'FRONTEND', "Expected '*' after 'import'");
  static readonly E1020: DiagnosticCode = new DiagnosticCode('E1020', 'FRONTEND', "Expected 'as' after '*' in import");
  static readonly E1021: DiagnosticCode = new DiagnosticCode('E1021', 'FRONTEND', 'Expected import alias name');
  static readonly E1022: DiagnosticCode = new DiagnosticCode('E1022', 'FRONTEND', "Expected 'from' after import alias");
  static readonly E1023: DiagnosticCode = new DiagnosticCode('E1023', 'FRONTEND', 'Expected string literal module path');
  static readonly E1024: DiagnosticCode = new DiagnosticCode('E1024', 'FRONTEND', "'export' must be followed by 'function' or 'class'");
  static readonly E1025: DiagnosticCode = new DiagnosticCode('E1025', 'FRONTEND', "Body expected after 'export'");
  static readonly E1026: DiagnosticCode = new DiagnosticCode('E1026', 'FRONTEND', "Expected 'catch' after try block");
  static readonly E1027: DiagnosticCode = new DiagnosticCode('E1027', 'FRONTEND', "Expected '(' after 'catch'");
  static readonly E1028: DiagnosticCode = new DiagnosticCode('E1028', 'FRONTEND', 'Expected catch variable name');
  static readonly E1029: DiagnosticCode = new DiagnosticCode('E1029', 'FRONTEND', 'Expected parameter name');
  static readonly E1030: DiagnosticCode = new DiagnosticCode('E1030', 'FRONTEND', "Expected 'null' after '|' in nullable type");
  static readonly E1031: DiagnosticCode = new DiagnosticCode('E1031', 'FRONTEND', "Expected ']' in array type");
  static readonly E1032: DiagnosticCode = new DiagnosticCode('E1032', 'FRONTEND', 'Expected type name');
  static readonly E1033: DiagnosticCode = new DiagnosticCode('E1033', 'FRONTEND', 'Invalid assignment target');
  static readonly E1034: DiagnosticCode = new DiagnosticCode('E1034', 'FRONTEND', 'Expected field name in member access');
  static readonly E1035: DiagnosticCode = new DiagnosticCode('E1035', 'FRONTEND', "Expected ']' to close bracket");
  static readonly E1037: DiagnosticCode = new DiagnosticCode('E1037', 'FRONTEND', 'Expected expression');
  static readonly E1038: DiagnosticCode = new DiagnosticCode('E1038', 'FRONTEND', "Expected property name or '}' in object literal");
  static readonly E1039: DiagnosticCode = new DiagnosticCode('E1039', 'FRONTEND', "Expected '(' after 'has'");
  static readonly E1040: DiagnosticCode = new DiagnosticCode('E1040', 'FRONTEND', 'Expected member access (obj.field) in has() expression');
  static readonly E1041: DiagnosticCode = new DiagnosticCode('E1041', 'FRONTEND', "Unexpected '}'");
  static readonly E1042: DiagnosticCode = new DiagnosticCode('E1042', 'FRONTEND', 'Invalid template literal');
  static readonly E1043: DiagnosticCode = new DiagnosticCode('E1043', 'FRONTEND', 'Invalid @jsonable directive placement');
  static readonly E1044: DiagnosticCode = new DiagnosticCode('E1044', 'FRONTEND', 'Unrecognized compiler directive');
  static readonly E1045: DiagnosticCode = new DiagnosticCode('E1045', 'FRONTEND', 'Invalid compiler directive argument');
  static readonly E1047: DiagnosticCode = new DiagnosticCode('E1047', 'FRONTEND', 'Rest parameters are not supported');
  static readonly E1048: DiagnosticCode = new DiagnosticCode('E1048', 'FRONTEND', 'Import declarations must precede all other top-level declarations');
  static readonly E1049: DiagnosticCode = new DiagnosticCode('E1049', 'FRONTEND', 'Only imports, functions, classes, and exports are allowed at module top level');
  static readonly E1050: DiagnosticCode = new DiagnosticCode('E1050', 'FRONTEND', "'import' and 'export' are only allowed at module top level");
  static readonly E1051: DiagnosticCode = new DiagnosticCode('E1051', 'FRONTEND', 'Function declarations in implementation files must have a body');
  static readonly E1052: DiagnosticCode = new DiagnosticCode('E1052', 'FRONTEND', 'Unsupported string escape');
  static readonly E1053: DiagnosticCode = new DiagnosticCode('E1053', 'FRONTEND', 'Missing statement terminator');
  static readonly E1054: DiagnosticCode = new DiagnosticCode('E1054', 'FRONTEND', 'Trailing comma in parameter list');
  static readonly E1055: DiagnosticCode = new DiagnosticCode('E1055', 'FRONTEND', 'Trailing comma in argument list');
  static readonly E1056: DiagnosticCode = new DiagnosticCode('E1056', 'FRONTEND', 'Chained comparison is not allowed');
  static readonly E1057: DiagnosticCode = new DiagnosticCode('E1057', 'FRONTEND', 'Local class declarations are not allowed');
  static readonly E1058: DiagnosticCode = new DiagnosticCode('E1058', 'FRONTEND', 'Type name admits at most one qualifier');
  static readonly E1059: DiagnosticCode = new DiagnosticCode('E1059', 'FRONTEND', "Unexpected ';'");

  private static ALL: DiagnosticCode[] = [
    DiagnosticCode.E1001, DiagnosticCode.E1002, DiagnosticCode.E1003, DiagnosticCode.E1004,
    DiagnosticCode.E1005, DiagnosticCode.E1006, DiagnosticCode.E1007, DiagnosticCode.E1008,
    DiagnosticCode.E1009, DiagnosticCode.E1010, DiagnosticCode.E1011, DiagnosticCode.E1012,
    DiagnosticCode.E1013, DiagnosticCode.E1014, DiagnosticCode.E1015, DiagnosticCode.E1016,
    DiagnosticCode.E1017, DiagnosticCode.E1018, DiagnosticCode.E1019, DiagnosticCode.E1020,
    DiagnosticCode.E1021, DiagnosticCode.E1022, DiagnosticCode.E1023, DiagnosticCode.E1024,
    DiagnosticCode.E1025, DiagnosticCode.E1026, DiagnosticCode.E1027, DiagnosticCode.E1028,
    DiagnosticCode.E1029, DiagnosticCode.E1030, DiagnosticCode.E1031, DiagnosticCode.E1032,
    DiagnosticCode.E1033, DiagnosticCode.E1034, DiagnosticCode.E1035, DiagnosticCode.E1037,
    DiagnosticCode.E1038, DiagnosticCode.E1039, DiagnosticCode.E1040, DiagnosticCode.E1041,
    DiagnosticCode.E1042, DiagnosticCode.E1043, DiagnosticCode.E1044, DiagnosticCode.E1045,
    DiagnosticCode.E1047, DiagnosticCode.E1048, DiagnosticCode.E1049, DiagnosticCode.E1050,
    DiagnosticCode.E1051, DiagnosticCode.E1052, DiagnosticCode.E1053, DiagnosticCode.E1054,
    DiagnosticCode.E1055, DiagnosticCode.E1056, DiagnosticCode.E1057, DiagnosticCode.E1058,
    DiagnosticCode.E1059
  ];

  static fromCode(code: string): DiagnosticCode | null {
    for (let i = 0; i < DiagnosticCode.ALL.length; i++) {
      if (DiagnosticCode.ALL[i].code === code) {
        return DiagnosticCode.ALL[i];
      }
    }
    return null;
  }
}
