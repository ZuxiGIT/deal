// In-memory virtual filesystem — the compiler never touches a real disk.
//
// Mirrors the on-device TeaVM surface (write/read/list in the JVM DealCli):
// the host stages the project into the VFS, invokes the compiler, and reads
// the emitted modules and diagnostics back out. The Ark runtime supplies the
// concrete implementation; the compiler consumes only this interface.

export interface Vfs {
  write(path: string, content: string): boolean;
  read(path: string): string | null;
  list(dir: string): string[];
}
