import UIAbility from "@ohos:app.ability.UIAbility";
import type Want from "@ohos:app.ability.Want";
import fs from "@ohos:file.fs";
import { runCommand } from "@bundle:dev.deal.harness/entry/ets/compiler/main";
const OUTPUT_NAME: string = 'output.txt';
function paramString(params: Record<string, Object> | undefined, key: string, fallback: string): string {
    if (params === undefined) {
        return fallback;
    }
    const value = params[key];
    return typeof value === 'string' && value.length > 0 ? value as string : fallback;
}
function writeText(path: string, text: string): void {
    const file = fs.openSync(path, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
    fs.writeSync(file.fd, text);
    fs.closeSync(file);
}
export default class EntryAbility extends UIAbility {
    onCreate(want: Want): void {
        const cmd = paramString(want.parameters, 'cmd', 'check');
        const sourceName = paramString(want.parameters, 'source', 'input.deal');
        let output: string;
        try {
            const sourcePath = this.context.filesDir + '/' + sourceName;
            const source = fs.readTextSync(sourcePath);
            output = runCommand([cmd, sourceName, source]);
        }
        catch (error) {
            output = 'ERROR: ' + (error instanceof Error ? error.message : String(error));
        }
        try {
            writeText(this.context.filesDir + '/' + OUTPUT_NAME, output);
        }
        catch (error) {
            console.error('deal-harness: failed to write output: '
                + (error instanceof Error ? error.message : String(error)));
        }
        this.context.terminateSelf();
    }
}
