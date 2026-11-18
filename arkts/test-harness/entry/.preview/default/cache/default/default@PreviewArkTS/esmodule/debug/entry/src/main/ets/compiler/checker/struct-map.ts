// StructMap — a minimal structural-equality map for canonical class
// identities (the JVM uses record equality; ArkTS Map uses reference ===).
export class StructMap<K, V> {
    private keys: K[] = [];
    private values: V[] = [];
    private equals: (a: K, b: K) => boolean;
    constructor(equals: (a: K, b: K) => boolean) {
        this.equals = equals;
    }
    get(key: K): V | undefined {
        for (let i = 0; i < this.keys.length; i++) {
            if (this.equals(this.keys[i], key)) {
                return this.values[i];
            }
        }
        return undefined;
    }
    put(key: K, value: V): void {
        for (let i = 0; i < this.keys.length; i++) {
            if (this.equals(this.keys[i], key)) {
                this.values[i] = value;
                return;
            }
        }
        this.keys.push(key);
        this.values.push(value);
    }
    keySet(): K[] {
        return this.keys.slice();
    }
    containsKey(key: K): boolean {
        return this.get(key) !== undefined;
    }
    isEmpty(): boolean {
        return this.keys.length === 0;
    }
}
