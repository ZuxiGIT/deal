import { DiagnosticResponsibility } from '../diagnostics/diagnostic-classification';

// Explicit registrations from JVM UiRepairDiagnostics and its core protocol
// registry. Unregistered codes leave the core classification untouched.
const SOURCE_CODES = new Set<string>([
  'UI1001', 'UI1002', 'UI1003', 'UI1004', 'UI1005', 'UI1006', 'UI1007', 'UI1008',
  'UI1009', 'UI1010', 'UI1011', 'UI1012', 'UI1013', 'UI1014', 'UI1015', 'UI1016',
  'UI1020', 'UI1021', 'UI1022', 'UI1023', 'UI1024', 'UI1025', 'UI1026', 'UI1027',
  'UI1028', 'UI1029', 'UI1030', 'UI1031',
  'UI2001', 'UI2002', 'UI2003', 'UI2004', 'UI2005', 'UI2006', 'UI2007', 'UI2008',
  'UI2010', 'UI2011', 'UI2012', 'UI2013', 'UI2014', 'UI2015', 'UI2016', 'UI2017',
  'UI2018', 'UI2019', 'UI2020', 'UI2021', 'UI2022', 'UI2023', 'UI2024', 'UI2025',
  'UI2026', 'UI2027', 'UI2028', 'UI2029', 'UI2030', 'UI2031', 'UI2032', 'UI2033',
  'UI2034', 'UI2035', 'UI2036', 'UI2037', 'UI2038', 'UI2039', 'UI2040', 'UI2041',
  'UI2042', 'UI2043', 'UI2044', 'UI2045', 'UI2046', 'UI2047', 'UI2048', 'UI2049',
  'UI2050', 'UI2051', 'UI2052', 'UI2053', 'UI2060', 'UI2061'
]);
const RUNTIME_CODES = new Set<string>(['UI3001', 'UI3002', 'UI3004']);
const PROTOCOL_CODES = new Set<string>([
  'CP1001', 'CP1002', 'CP1003', 'CP1004', 'CP1005', 'CP1006', 'CP1007',
  'CP1010', 'CP1011', 'CP1012', 'CP1013', 'CP1020', 'CP1021', 'CP1022', 'CP1023',
  'CP1024', 'CP1025', 'CP1026', 'CP1027', 'CP1028', 'CP1029', 'CP1030',
  'CP2001', 'CP2002', 'CP2003', 'CP2004', 'CP2020', 'CP2021', 'CP2022', 'CP2023',
  'CP2024', 'CP2025', 'CP2026'
]);

export function uiResponsibility(code: string): string | null {
  if (SOURCE_CODES.has(code)) return DiagnosticResponsibility.SOURCE_CONTRACT;
  if (RUNTIME_CODES.has(code)) return DiagnosticResponsibility.RUNTIME_CONTRACT;
  if (PROTOCOL_CODES.has(code)) return DiagnosticResponsibility.PROTOCOL_CONTRACT;
  if (code === 'CP2999') return DiagnosticResponsibility.COMPILER_CONTRACT;
  return null;
}
