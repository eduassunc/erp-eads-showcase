import Decimal from 'decimal.js';

export type Num = Decimal.Value;
export { Decimal };

/** Arredondamento comercial (meio para cima), padrão em documentos fiscais brasileiros. */
Decimal.set({ precision: 40, rounding: Decimal.ROUND_HALF_UP });

export const D = (v: Num): Decimal => new Decimal(v);
export const money = (v: Num): Decimal => D(v).toDecimalPlaces(2);
export const qty = (v: Num): Decimal => D(v).toDecimalPlaces(4);
export const unitCost = (v: Num): Decimal => D(v).toDecimalPlaces(6);

/**
 * Divide um valor em N parcelas sem perder centavos.
 * Os centavos que sobram vão para as primeiras parcelas: 100 / 3 → 33,34 · 33,33 · 33,33.
 */
export function splitInstallments(total: Num, n: number): Decimal[] {
  if (!Number.isInteger(n) || n < 1) throw new RangeError('Número de parcelas inválido');
  const cents = D(total).mul(100).toDecimalPlaces(0);
  if (cents.isNegative()) throw new RangeError('Valor negativo');
  const base = cents.divToInt(n);
  const remainder = cents.minus(base.mul(n)).toNumber();
  return Array.from({ length: n }, (_, i) => base.plus(i < remainder ? 1 : 0).div(100));
}

/** Soma uma lista de valores. */
export const sum = (values: Num[]): Decimal => values.reduce<Decimal>((acc, v) => acc.plus(v), D(0));
