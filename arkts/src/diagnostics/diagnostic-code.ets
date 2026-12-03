// DiagnosticCode — port of deal.diagnostics.DiagnosticCode (frontend E1xxx
// slice: the codes the lexer and parser emit). Extended per phase as the port
// grows; fromCode resolves the registered spelling or returns null.

import {
  DiagnosticCategory, DiagnosticClassification, DiagnosticResponsibility
} from './diagnostic-classification';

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

  static readonly E2000: DiagnosticCode = new DiagnosticCode('E2000', 'FRONTEND', "'break' or 'continue' outside loop");
  static readonly E2001: DiagnosticCode = new DiagnosticCode('E2001', 'FRONTEND', 'Undeclared identifier');
  static readonly E2002: DiagnosticCode = new DiagnosticCode('E2002', 'FRONTEND', 'Redeclaration in same scope');
  static readonly E2003: DiagnosticCode = new DiagnosticCode('E2003', 'FRONTEND', 'Module not found');
  static readonly E2004: DiagnosticCode = new DiagnosticCode('E2004', 'FRONTEND', 'Export not found in module');
  static readonly E2005: DiagnosticCode = new DiagnosticCode('E2005', 'FRONTEND', 'Circular import');
  static readonly E2006: DiagnosticCode = new DiagnosticCode('E2006', 'FRONTEND', 'Import-shadowed by earlier declaration');
  static readonly E2007: DiagnosticCode = new DiagnosticCode('E2007', 'FRONTEND', 'Declaration shadowed by earlier import');
  static readonly E2008: DiagnosticCode = new DiagnosticCode('E2008', 'FRONTEND', "User-declared identifiers must not contain '$'");
  static readonly E2009: DiagnosticCode = new DiagnosticCode('E2009', 'FRONTEND', 'Import of external host module not declared in deal.json externals');
  static readonly E2010: DiagnosticCode = new DiagnosticCode('E2010', 'FRONTEND', 'Invalid project configuration or class identity');
  static readonly E2011: DiagnosticCode = new DiagnosticCode('E2011', 'FRONTEND', "Entry module 'main' must have non-async signature '(): null'");
  static readonly E2012: DiagnosticCode = new DiagnosticCode('E2012', 'FRONTEND', "Entry module must export 'main'");
  static readonly E2013: DiagnosticCode = new DiagnosticCode('E2013', 'FRONTEND', 'Class declaration shadows an enclosing class of the same name');
  static readonly E3001: DiagnosticCode = new DiagnosticCode('E3001', 'FRONTEND', 'Type mismatch');
  static readonly E3002: DiagnosticCode = new DiagnosticCode('E3002', 'FRONTEND', 'Cannot infer type of empty literal');
  static readonly E3003: DiagnosticCode = new DiagnosticCode('E3003', 'FRONTEND', 'Table field read requires contextual target type');
  static readonly E3004: DiagnosticCode = new DiagnosticCode('E3004', 'FRONTEND', 'Unknown type');
  static readonly E3005: DiagnosticCode = new DiagnosticCode('E3005', 'FRONTEND', 'Invalid nullable type');
  static readonly E3006: DiagnosticCode = new DiagnosticCode('E3006', 'FRONTEND', 'Incomparable types');
  static readonly E3007: DiagnosticCode = new DiagnosticCode('E3007', 'FRONTEND', 'Invalid operand types');
  static readonly E3008: DiagnosticCode = new DiagnosticCode('E3008', 'FRONTEND', 'Not callable');
  static readonly E3009: DiagnosticCode = new DiagnosticCode('E3009', 'FRONTEND', 'Call argument count mismatch');
  static readonly E3010: DiagnosticCode = new DiagnosticCode('E3010', 'FRONTEND', "Invalid operand types for '+'");
  static readonly E3011: DiagnosticCode = new DiagnosticCode('E3011', 'FRONTEND', 'Array element type mismatch');
  static readonly E3012: DiagnosticCode = new DiagnosticCode('E3012', 'FRONTEND', "'await' outside async function");
  static readonly E3013: DiagnosticCode = new DiagnosticCode('E3013', 'FRONTEND', "'await' on non-async call");
  static readonly E3014: DiagnosticCode = new DiagnosticCode('E3014', 'FRONTEND', "Async call without 'await'");
  static readonly E3015: DiagnosticCode = new DiagnosticCode('E3015', 'FRONTEND', 'Invalid for-of iterable type');
  static readonly E3016: DiagnosticCode = new DiagnosticCode('E3016', 'FRONTEND', 'Template literal interpolation type mismatch');
  static readonly E3017: DiagnosticCode = new DiagnosticCode('E3017', 'FRONTEND', 'Array length is read-only');
  static readonly E3018: DiagnosticCode = new DiagnosticCode('E3018', 'FRONTEND', 'Table index key must have static type string');
  static readonly E3019: DiagnosticCode = new DiagnosticCode('E3019', 'FRONTEND', 'Class assignment across distinct declarations');
  static readonly E4001: DiagnosticCode = new DiagnosticCode('E4001', 'FRONTEND', 'Class field without default is not valid');
  static readonly E4002: DiagnosticCode = new DiagnosticCode('E4002', 'FRONTEND', 'Field not declared in class');
  static readonly E4003: DiagnosticCode = new DiagnosticCode('E4003', 'FRONTEND', 'Field type mismatch in class literal');
  static readonly E4004: DiagnosticCode = new DiagnosticCode('E4004', 'FRONTEND', 'Cannot delete required field');
  static readonly E4005: DiagnosticCode = new DiagnosticCode('E4005', 'FRONTEND', 'Invalid has() argument');
  static readonly E4006: DiagnosticCode = new DiagnosticCode('E4006', 'FRONTEND', 'Cannot declare class Error');
  static readonly E4007: DiagnosticCode = new DiagnosticCode('E4007', 'FRONTEND', 'Non-jsonable field type');
  static readonly E4008: DiagnosticCode = new DiagnosticCode('E4008', 'FRONTEND', 'Circular @jsonable class dependency');
  static readonly E5001: DiagnosticCode = new DiagnosticCode('E5001', 'FRONTEND', 'Function argument mismatch');
  static readonly E5002: DiagnosticCode = new DiagnosticCode('E5002', 'FRONTEND', 'Missing return on some path');
  static readonly E5003: DiagnosticCode = new DiagnosticCode('E5003', 'FRONTEND', 'Return type mismatch');
  static readonly E5004: DiagnosticCode = new DiagnosticCode('E5004', 'FRONTEND', 'Spread call argument count mismatch');
  static readonly E6000: DiagnosticCode = new DiagnosticCode('E6000', 'BACKEND_LOWERING', 'Unsupported statement type');
  static readonly E6001: DiagnosticCode = new DiagnosticCode('E6001', 'BACKEND_LOWERING', 'Continue outside loop');
  static readonly E6002: DiagnosticCode = new DiagnosticCode('E6002', 'BACKEND_LOWERING', 'Cannot break/continue across try boundary');
  static readonly E6003: DiagnosticCode = new DiagnosticCode('E6003', 'BACKEND_LOWERING', 'Rest parameters are not part of the language');
  static readonly E6004: DiagnosticCode = new DiagnosticCode('E6004', 'BACKEND_LOWERING', 'Entry module must export non-async main(): null');
  static readonly E6005: DiagnosticCode = new DiagnosticCode('E6005', 'BACKEND_LOWERING', 'Common semantic lowering failed');
  static readonly E7001: DiagnosticCode = new DiagnosticCode('E7001', 'FRONTEND', 'Declaration file cannot contain executable statement');
  static readonly E8001: DiagnosticCode = new DiagnosticCode('E8001', 'RUNTIME', 'Type check failed');
  static readonly E8002: DiagnosticCode = new DiagnosticCode('E8002', 'RUNTIME', 'Array index out of bounds');
  static readonly E8003: DiagnosticCode = new DiagnosticCode('E8003', 'RUNTIME', 'Array element type check failed');
  static readonly E8006: DiagnosticCode = new DiagnosticCode('E8006', 'RUNTIME', 'Integer exponent must be non-negative');
  static readonly E8007: DiagnosticCode = new DiagnosticCode('E8007', 'RUNTIME', 'Extra field in class instance');
  static readonly E8010: DiagnosticCode = new DiagnosticCode('E8010', 'RUNTIME', 'Function signature mismatch');
  static readonly E8011: DiagnosticCode = new DiagnosticCode('E8011', 'RUNTIME', 'Missing or invalid host export');
  private static ALL: DiagnosticCode[] = [
    DiagnosticCode.E1001,
    DiagnosticCode.E1002,
    DiagnosticCode.E1003,
    DiagnosticCode.E1004,
    DiagnosticCode.E1005,
    DiagnosticCode.E1006,
    DiagnosticCode.E1007,
    DiagnosticCode.E1008,
    DiagnosticCode.E1009,
    DiagnosticCode.E1010,
    DiagnosticCode.E1011,
    DiagnosticCode.E1012,
    DiagnosticCode.E1013,
    DiagnosticCode.E1014,
    DiagnosticCode.E1015,
    DiagnosticCode.E1016,
    DiagnosticCode.E1017,
    DiagnosticCode.E1018,
    DiagnosticCode.E1019,
    DiagnosticCode.E1020,
    DiagnosticCode.E1021,
    DiagnosticCode.E1022,
    DiagnosticCode.E1023,
    DiagnosticCode.E1024,
    DiagnosticCode.E1025,
    DiagnosticCode.E1026,
    DiagnosticCode.E1027,
    DiagnosticCode.E1028,
    DiagnosticCode.E1029,
    DiagnosticCode.E1030,
    DiagnosticCode.E1031,
    DiagnosticCode.E1032,
    DiagnosticCode.E1033,
    DiagnosticCode.E1034,
    DiagnosticCode.E1035,
    DiagnosticCode.E1037,
    DiagnosticCode.E1038,
    DiagnosticCode.E1039,
    DiagnosticCode.E1040,
    DiagnosticCode.E1041,
    DiagnosticCode.E1042,
    DiagnosticCode.E1043,
    DiagnosticCode.E1044,
    DiagnosticCode.E1045,
    DiagnosticCode.E1047,
    DiagnosticCode.E1048,
    DiagnosticCode.E1049,
    DiagnosticCode.E1050,
    DiagnosticCode.E1051,
    DiagnosticCode.E1052,
    DiagnosticCode.E1053,
    DiagnosticCode.E1054,
    DiagnosticCode.E1055,
    DiagnosticCode.E1056,
    DiagnosticCode.E1057,
    DiagnosticCode.E1058,
    DiagnosticCode.E1059,
    DiagnosticCode.E2000,
    DiagnosticCode.E2001,
    DiagnosticCode.E2002,
    DiagnosticCode.E2003,
    DiagnosticCode.E2004,
    DiagnosticCode.E2005,
    DiagnosticCode.E2006,
    DiagnosticCode.E2007,
    DiagnosticCode.E2008,
    DiagnosticCode.E2009,
    DiagnosticCode.E2010,
    DiagnosticCode.E2011,
    DiagnosticCode.E2012,
    DiagnosticCode.E2013,
    DiagnosticCode.E3001,
    DiagnosticCode.E3002,
    DiagnosticCode.E3003,
    DiagnosticCode.E3004,
    DiagnosticCode.E3005,
    DiagnosticCode.E3006,
    DiagnosticCode.E3007,
    DiagnosticCode.E3008,
    DiagnosticCode.E3009,
    DiagnosticCode.E3010,
    DiagnosticCode.E3011,
    DiagnosticCode.E3012,
    DiagnosticCode.E3013,
    DiagnosticCode.E3014,
    DiagnosticCode.E3015,
    DiagnosticCode.E3016,
    DiagnosticCode.E3017,
    DiagnosticCode.E3018,
    DiagnosticCode.E3019,
    DiagnosticCode.E4001,
    DiagnosticCode.E4002,
    DiagnosticCode.E4003,
    DiagnosticCode.E4004,
    DiagnosticCode.E4005,
    DiagnosticCode.E4006,
    DiagnosticCode.E4007,
    DiagnosticCode.E4008,
    DiagnosticCode.E5001,
    DiagnosticCode.E5002,
    DiagnosticCode.E5003,
    DiagnosticCode.E5004,
    DiagnosticCode.E6000,
    DiagnosticCode.E6001,
    DiagnosticCode.E6002,
    DiagnosticCode.E6003,
    DiagnosticCode.E6004,
    DiagnosticCode.E6005,
    DiagnosticCode.E7001,
    DiagnosticCode.E8001,
    DiagnosticCode.E8002,
    DiagnosticCode.E8003,
    DiagnosticCode.E8006,
    DiagnosticCode.E8007,
    DiagnosticCode.E8010,
    DiagnosticCode.E8011,
  ];

  static fromCode(code: string): DiagnosticCode | null {
    for (let i = 0; i < DiagnosticCode.ALL.length; i++) {
      if (DiagnosticCode.ALL[i].code === code) {
        return DiagnosticCode.ALL[i];
      }
    }
    return null;
  }

  static classificationFor(code: string): DiagnosticClassification | null {
    const registered = DiagnosticCode.fromCode(code);
    return registered === null ? null : registered.classification();
  }

  classification(): DiagnosticClassification {
    let category: string;
    switch (this.code) {
      case 'E1001': case 'E1002': case 'E1003': case 'E1004': case 'E1005':
      case 'E1006': case 'E1007': case 'E1008': case 'E1009': case 'E1010':
      case 'E1011': case 'E1012': case 'E1013': case 'E1014': case 'E1015':
      case 'E1016': case 'E1017': case 'E1018': case 'E1019': case 'E1020':
      case 'E1021': case 'E1022': case 'E1023': case 'E1024': case 'E1025':
      case 'E1026': case 'E1027': case 'E1028': case 'E1029': case 'E1030':
      case 'E1031': case 'E1032': case 'E1033': case 'E1034': case 'E1035':
      case 'E1037': case 'E1038': case 'E1039': case 'E1040': case 'E1041':
      case 'E1042': case 'E1043': case 'E1044': case 'E1045': case 'E1047':
      case 'E1048': case 'E1049': case 'E1050': case 'E1051': case 'E1052':
      case 'E1053': case 'E1054': case 'E1055': case 'E1056': case 'E1057':
      case 'E1058': case 'E1059':
        category = DiagnosticCategory.SYNTAX;
        break;
      case 'E2000': case 'E5002':
        category = DiagnosticCategory.CONTROL_FLOW;
        break;
      case 'E2001': case 'E2002': case 'E2006': case 'E2007': case 'E2008': case 'E2013':
        category = DiagnosticCategory.NAME_RESOLUTION;
        break;
      case 'E2003': case 'E2004': case 'E2005': case 'E2009':
        category = DiagnosticCategory.MODULE_RESOLUTION;
        break;
      case 'E2010':
        category = DiagnosticCategory.CONFIGURATION;
        break;
      case 'E2011': case 'E2012': case 'E3008': case 'E3009':
      case 'E5001': case 'E5003': case 'E5004':
        category = DiagnosticCategory.CALL;
        break;
      case 'E3001': case 'E3002': case 'E3003': case 'E3004': case 'E3005':
      case 'E3006': case 'E3007': case 'E3010': case 'E3011': case 'E3012':
      case 'E3013': case 'E3014': case 'E3015': case 'E3016': case 'E3017':
      case 'E3018': case 'E3019':
        category = DiagnosticCategory.TYPE_CHECKING;
        break;
      case 'E4001': case 'E4002': case 'E4003': case 'E4004': case 'E4005':
      case 'E4006': case 'E4007': case 'E4008':
        category = DiagnosticCategory.CONSTRUCTION;
        break;
      case 'E6000': case 'E6001': case 'E6002': case 'E6003': case 'E6004': case 'E6005':
        category = DiagnosticCategory.LOWERING;
        break;
      case 'E7001':
        category = DiagnosticCategory.DECLARATION_FILE;
        break;
      case 'E8001': case 'E8002': case 'E8003': case 'E8006': case 'E8007':
      case 'E8010': case 'E8011':
        category = DiagnosticCategory.RUNTIME_BOUNDARY;
        break;
      default:
        category = DiagnosticCategory.PROTOCOL;
        break;
    }
    let responsibility: string;
    if (this.code === 'E2010') {
      responsibility = DiagnosticResponsibility.CONFIGURATION_CONTRACT;
    } else if (this.code === 'E8011') {
      responsibility = DiagnosticResponsibility.HOST_CONTRACT;
    } else if (this.phase === 'FRONTEND') {
      responsibility = DiagnosticResponsibility.SOURCE_CONTRACT;
    } else if (this.phase === 'BACKEND_LOWERING') {
      responsibility = DiagnosticResponsibility.COMPILER_CONTRACT;
    } else if (this.phase === 'RUNTIME') {
      responsibility = DiagnosticResponsibility.RUNTIME_CONTRACT;
    } else {
      responsibility = DiagnosticResponsibility.PROTOCOL_CONTRACT;
    }
    return new DiagnosticClassification(this.phase, category, responsibility);
  }
}
