// ContainerPayloadDescriptors — port of the container payload descriptor
// bridge: element/result descriptors from checked types.

import { DealType } from '../types/types';
import { RuntimeDescriptor } from './ir/runtime-descriptor';
import { DescriptorService, DescriptorDefect } from './checked-input';

export class ContainerPayloadDefect extends Error {
  constructor(message: string) {
    super(message);
  }
}

export class ContainerPayloadDescriptors {
  static readonly DESCRIPTOR_UNREPRESENTABLE: string = 'DESCRIPTOR_UNREPRESENTABLE';

  static elementDescriptorOf(elementType: DealType): RuntimeDescriptor {
    if (elementType === null) {
      throw new Error('elementType must not be null');
    }
    try {
      return DescriptorService.describe(elementType);
    } catch (error) {
      throw new ContainerPayloadDefect('ContainerPayloadDescriptors.elementDescriptorOf: '
        + (error instanceof Error ? error.message : String(error)));
    }
  }

  static resultDescriptorOf(resultType: DealType): RuntimeDescriptor {
    if (resultType === null) {
      throw new Error('resultType must not be null');
    }
    try {
      return DescriptorService.describe(resultType);
    } catch (error) {
      throw new ContainerPayloadDefect('ContainerPayloadDescriptors.resultDescriptorOf: '
        + (error instanceof Error ? error.message : String(error)));
    }
  }
}
