/**
 * Form schema of the received-money settings (client-safe). Input is raw form data (strings); the
 * bounds mirror the CHECK constraints of `movement_settings` (SAN-217). The tolerance is typed in
 * Argentine format (`0,50`) or with a dot, and goes out as a canonical two-decimal string.
 */
import { z } from 'zod';

export const MOVEMENT_SETTINGS_FIELDS = [
	'claimExpiryDays',
	'cashMaxDaysWithoutSettlement',
	'matchWindowHours',
	'amountTolerance',
	'reason'
] as const;

const whole = (label: string, min: number, max: number) =>
	z
		.string()
		.trim()
		.regex(/^\d+$/, `${label}: ingresar un número entero.`)
		.transform(Number)
		.refine((n) => n >= min && n <= max, `${label}: debe estar entre ${min} y ${max}.`);

export const movementSettingsSchema = z.object({
	claimExpiryDays: whole('Vencimiento de reclamos', 1, 365),
	cashMaxDaysWithoutSettlement: whole('Antigüedad máxima del efectivo', 1, 365),
	matchWindowHours: whole('Ventana de coincidencia', 1, 168),
	amountTolerance: z
		.string()
		.trim()
		.regex(/^\d{1,3}([.,]\d{1,2})?$/, 'Tolerancia: ingresar un monto, por ejemplo 0,50.')
		.transform((s) => s.replace(',', '.'))
		.refine((s) => Number(s) <= 100, 'Tolerancia: no puede superar $ 100.')
		.transform((s) => Number(s).toFixed(2)),
	reason: z
		.string()
		.trim()
		.min(1, 'Motivo: indicar el motivo del cambio.')
		.max(1000, 'Motivo: es demasiado largo.')
});

export type MovementSettingsInput = z.infer<typeof movementSettingsSchema>;

export interface MovementSettings {
	claimExpiryDays: number;
	cashMaxDaysWithoutSettlement: number;
	matchWindowHours: number;
	/** Pesos, two decimals. */
	amountTolerance: string;
	updatedAt: string | null;
}
