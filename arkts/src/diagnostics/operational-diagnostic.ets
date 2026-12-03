import { DiagnosticFacts } from './diagnostic-facts';

export class OperationalDiagnostic {
  readonly reason: string;
  readonly phase: string;
  readonly category: string;
  readonly responsibility: string;
  readonly message: string;
  readonly facts: DiagnosticFacts;

  constructor(reason: string, phase: string, category: string, responsibility: string,
              message: string, facts?: DiagnosticFacts | null) {
    if (reason === null) {
      throw new Error('reason');
    }
    if (phase === null) {
      throw new Error('phase');
    }
    if (category === null) {
      throw new Error('category');
    }
    if (responsibility === null) {
      throw new Error('responsibility');
    }
    if (message === null) {
      throw new Error('message');
    }
    this.reason = reason;
    this.phase = phase;
    this.category = category;
    this.responsibility = responsibility;
    this.message = message;
    this.facts = facts === undefined || facts === null ? DiagnosticFacts.EMPTY : facts;
  }
}
