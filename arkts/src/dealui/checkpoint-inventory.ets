// Port of UiCheckpointCompiler.Inventory. The caller must supply the complete
// declaration registration seeds and the very same lowered modules used by JS
// emission, in their producer order. This is a projection, not admission or
// a source-level type analysis.
import { ClassLayout, ClassFieldLayout } from '../semantic/ir/execution-binding';
import { ModuleId } from '../semantic/ir/ids';
import { LoweredModuleUnit } from '../semantic/ir/lowered-module-unit';
import { RuntimeDescriptor, DescArray, DescTable, DescNullable, DescFunc } from '../semantic/ir/runtime-descriptor';
import { CanonicalJson } from '../semantic/ir/canonical-json';

class Inventory {
  private readonly elements: Set<string> = new Set<string>();
  private readonly records: Set<string> = new Set<string>(['record']);
  private readonly classes: Map<string, ClassLayout> = new Map<string, ClassLayout>();

  type(descriptor: RuntimeDescriptor): void {
    if (descriptor instanceof DescArray) {
      this.elements.add(descriptor.element.canonicalSpecText());
      this.type(descriptor.element);
    } else if (descriptor instanceof DescTable) {
      this.records.add(descriptor.canonicalSpecText());
    } else if (descriptor instanceof DescNullable) {
      this.type(descriptor.inner);
    } else if (descriptor instanceof DescFunc) {
      descriptor.paramTypes.forEach((parameter: RuntimeDescriptor) => this.type(parameter));
      this.type(descriptor.returnType);
    }
  }

  layout(layout: ClassLayout): void {
    this.classes.set(layout.classId.text(), layout);
    layout.fields.forEach((field: ClassFieldLayout) => this.type(field.descriptor));
  }

  private static quote(value: string): string {
    return CanonicalJson.serializeText(CanonicalJson.str(value));
  }

  artifact(): string {
    // Contextual Record JSON decoding creates unknown[] at arbitrary depths.
    this.elements.add('unknown');
    const elements: string[] = [];
    const records: string[] = [];
    const classes: string[] = [];
    this.elements.forEach((element: string) => elements.push(Inventory.quote(element)));
    this.records.forEach((record: string) => records.push(Inventory.quote(record)));
    this.classes.forEach((layout: ClassLayout, id: string) => {
      const fields: string[] = [];
      for (let i = 0; i < layout.fields.length; i++) {
        const field = layout.fields[i];
        fields.push('{"name":' + Inventory.quote(field.name)
          + ',"descriptor":' + Inventory.quote(field.descriptor.canonicalSpecText())
          + ',"optional":' + !field.required + '}');
      }
      classes.push(Inventory.quote(id) + ':[' + fields.join(',') + ']');
    });
    return '"use strict";\nmodule.exports={"elements":[' + elements.join(',')
      + '],"records":[' + records.join(',') + '],"classes":{'
      + classes.join(',') + '}};\n';
  }
}

export function renderCheckpointInventory(seedLayouts: Map<string, ClassLayout>,
                                          modules: Map<ModuleId, LoweredModuleUnit>): string {
  if (modules.size === 0) {
    throw new Error('checkpoint inventory requires a lowered implementation project');
  }
  const inventory = new Inventory();
  inventory.layout(ClassLayout.BUILTIN_ERROR);
  seedLayouts.forEach((layout: ClassLayout, id: string) => {
    if (layout.classId.text() !== id) {
      throw new Error('checkpoint layout identity differs from its registration: ' + id);
    }
    inventory.layout(layout);
  });
  modules.forEach((unit: LoweredModuleUnit) => {
    unit.classLayouts.forEach((layout: ClassLayout) => inventory.layout(layout));
    for (let i = 0; i < unit.ops.length; i++) {
      const op = unit.ops[i];
      const result = op.resultType;
      if (result instanceof RuntimeDescriptor) {
        inventory.type(result);
      }
      op.operandTypes.forEach((operand: RuntimeDescriptor) => inventory.type(operand));
    }
  });
  return inventory.artifact();
}
