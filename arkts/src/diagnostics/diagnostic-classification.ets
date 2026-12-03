export class DiagnosticCategory {
  static readonly SYNTAX: string = 'SYNTAX';
  static readonly NAME_RESOLUTION: string = 'NAME_RESOLUTION';
  static readonly MODULE_RESOLUTION: string = 'MODULE_RESOLUTION';
  static readonly CONFIGURATION: string = 'CONFIGURATION';
  static readonly TYPE_CHECKING: string = 'TYPE_CHECKING';
  static readonly CONSTRUCTION: string = 'CONSTRUCTION';
  static readonly CALL: string = 'CALL';
  static readonly CONTROL_FLOW: string = 'CONTROL_FLOW';
  static readonly LOWERING: string = 'LOWERING';
  static readonly DECLARATION_FILE: string = 'DECLARATION_FILE';
  static readonly RUNTIME_BOUNDARY: string = 'RUNTIME_BOUNDARY';
  static readonly PROTOCOL: string = 'PROTOCOL';
}

export class DiagnosticResponsibility {
  static readonly SOURCE_CONTRACT: string = 'SOURCE_CONTRACT';
  static readonly CONFIGURATION_CONTRACT: string = 'CONFIGURATION_CONTRACT';
  static readonly HOST_CONTRACT: string = 'HOST_CONTRACT';
  static readonly COMPILER_CONTRACT: string = 'COMPILER_CONTRACT';
  static readonly RUNTIME_CONTRACT: string = 'RUNTIME_CONTRACT';
  static readonly PROTOCOL_CONTRACT: string = 'PROTOCOL_CONTRACT';
}

export class DiagnosticClassification {
  readonly phase: string;
  readonly category: string;
  readonly responsibility: string;

  constructor(phase: string, category: string, responsibility: string) {
    if (phase === null) {
      throw new Error('phase');
    }
    if (category === null) {
      throw new Error('category');
    }
    if (responsibility === null) {
      throw new Error('responsibility');
    }
    this.phase = phase;
    this.category = category;
    this.responsibility = responsibility;
  }
}
