// LoweringContextHash — port of the lowering-context hash projection.

import { CanonicalJson } from './canonical-json';
import { SemanticProfile } from './module-tail';

export class LoweringContextHash {
  static of(semanticProfile: SemanticProfile, capabilityRegistryHash: string): string {
    if (semanticProfile === null) {
      throw new Error('semanticProfile must not be null');
    }
    if (capabilityRegistryHash === null) {
      throw new Error('capabilityRegistryHash must not be null');
    }
    const json = CanonicalJson.obj([
      CanonicalJson.e('capabilityRegistryHash', CanonicalJson.str(capabilityRegistryHash)),
      CanonicalJson.e('semanticProfile', CanonicalJson.str(semanticProfile.name))
    ]);
    return CanonicalJson.sha256Hex(CanonicalJson.serializeBytes(json));
  }
}
