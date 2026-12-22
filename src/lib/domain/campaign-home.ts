import { formatDateTime, formatMoney, formatNumber } from '$lib/format';
import { cutoffCountdown, type NextDraw, type SubmittedSummary } from './dashboard';
import { centsToDecimalString, parseMoneyToCents } from './money';
import { pendingSaleAlertText, unconfirmedMovements, type DrawAlerts } from './movements';

/**
 * «Para resolver» on the campaign home (UX plan PR 13): what is waiting for someone, each item with
 * the place that resolves it. Built from the figures the page already loads, so the list is empty
 * when nothing waits and the section is not drawn. Pure: the page resolves the targets to links.
 */

/** Where an item is resolved. The page turns it into a link (or into the list it opens in place). */
export type HomeTaskTarget =
	/** The collector's open settlement. */
	| { kind: 'settlement'; settlementId: string }
	/** A new settlement for that collector (there is none open). */
	| { kind: 'new-settlement'; collectorId: string }
	/** The settlements list, open ones only. */
	| { kind: 'open-settlements' }
	/** The bonds themselves, listed under the item: no screen lists them. */
	| { kind: 'at-risk-bonds' }
	/** The received-movements inbox (S1-14). */
	| { kind: 'movements' }
	/** «Ventas por confirmar» (SAN-179). */
	| { kind: 'pending-sales' };

export interface HomeTask {
	key: string;
	title: string;
	detail: string;
	/** Null when the role cannot go where the item is resolved: it is told, without a link. */
	target: HomeTaskTarget | null;
	/** What following the target does, in words. */
	action: string;
}

export interface HomeTasksInput {
	/** Collector-submitted payments waiting (null without the operational report). */
	submitted: SubmittedSummary | null;
	nextDraw: NextDraw | null;
	/** Open settlements of the campaign (null when the role does not see settlements). */
	openSettlements: number | null;
	/** S1-14 draw alerts of received money (null when not loaded). */
	drawAlerts?: DrawAlerts | null;
	can: {
		viewSettlements: boolean;
		openSettlement: boolean;
		viewMovements?: boolean;
		confirmSales?: boolean;
	};
	now?: Date;
}

const plural = (count: number, one: string, many: string) =>
	`${formatNumber(count)} ${count === 1 ? one : many}`;

export function homeTasks(input: HomeTasksInput): HomeTask[] {
	const tasks: HomeTask[] = [];
	const cutoffAlerts = input.drawAlerts?.beforeCutoff ?? [];
	// Unprocessed collector cash is listed once, as «cobro enviado», which carries the draw it would miss (Juan, #50).
	const cashDraw = cutoffAlerts.find((a) => (a.cashMovements ?? 0) > 0);
	const drawNote = (one: boolean) =>
		cashDraw
			? ` Si no se ${one ? 'procesa' : 'procesan'} antes de congelar el padrón de «${cashDraw.name}», no ${one ? 'cuenta' : 'cuentan'} en ese sorteo.`
			: '';

	for (const row of input.submitted?.byCollector ?? []) {
		if (row.count <= 0) continue;
		const one = row.count === 1;
		const amount = formatMoney(wholePesos(row.amount));
		const title = `${plural(row.count, 'cobro enviado', 'cobros enviados')} por ${row.collectorName} sin procesar`;
		if (!input.can.viewSettlements) {
			tasks.push({
				key: `submitted-${row.collectorId}`,
				title,
				detail: `${amount}. Se ${one ? 'incluye o se rechaza' : 'incluyen o se rechazan'} desde su rendición.${drawNote(one)}`,
				target: null,
				action: ''
			});
		} else if (row.openSettlementId) {
			tasks.push({
				key: `submitted-${row.collectorId}`,
				title,
				detail: `${amount}. Su rendición no se puede cerrar hasta ${one ? 'incluirlo o rechazarlo' : 'incluirlos o rechazarlos'}.${drawNote(one)}`,
				target: { kind: 'settlement', settlementId: row.openSettlementId },
				action: 'Abrir la rendición'
			});
		} else {
			tasks.push({
				key: `submitted-${row.collectorId}`,
				title,
				detail: `${amount}. No tiene una rendición abierta: hace falta una para ${one ? 'incluirlo o rechazarlo' : 'incluirlos o rechazarlos'}.${drawNote(one)}`,
				target: input.can.openSettlement
					? { kind: 'new-settlement', collectorId: row.collectorId }
					: { kind: 'open-settlements' },
				action: input.can.openSettlement ? 'Abrir una rendición' : 'Ver rendiciones'
			});
		}
	}

	const draw = input.nextDraw;
	if (draw && draw.atRiskCount > 0) {
		const countdown = cutoffCountdown(draw.paymentCutoffAt, input.now);
		// Once the roster is frozen, or the cutoff passed, the bonds are out; before that, they may be.
		const out = draw.status === 'roster_frozen' || countdown.state === 'passed';
		// A final draw takes only fully paid bonds, whatever installment is stored (SAN-246).
		const requires =
			draw.type !== 'final' && draw.requiredInstallmentNumber
				? `El sorteo exige la cuota ${draw.requiredInstallmentNumber} paga.`
				: 'El sorteo exige el pago total.';
		const cutoff = formatDateTime(draw.paymentCutoffAt);
		const when = out
			? `El corte fue el ${cutoff}.`
			: countdown.state === 'today'
				? `El corte es hoy, ${cutoff}.`
				: `El corte es el ${cutoff}: ${countdown.days === 1 ? 'falta 1 día' : `faltan ${formatNumber(countdown.days)} días`}.`;
		const one = draw.atRiskCount === 1;
		tasks.push({
			key: `draw-${draw.id}`,
			title: `${plural(draw.atRiskCount, 'bono vendido', 'bonos vendidos')} ${
				out
					? one
						? 'no entra en'
						: 'no entran en'
					: one
						? 'puede quedar fuera de'
						: 'pueden quedar fuera de'
			} «${draw.name}»`,
			detail: `${requires} ${when}`,
			target: { kind: 'at-risk-bonds' },
			action: one ? 'Ver el bono' : 'Ver los bonos'
		});
	}

	// S1-14 (design 5.11): money dated before a cutoff that is not confirmed yet does not count in that draw.
	// One item, for the draw with the nearest cutoff (the list comes ordered by cutoff); the same movements
	// usually precede every later cutoff too, so one item per draw repeated them on a phone-length home.
	// Collector cash still unprocessed is left out here: «cobro enviado» above already lists it.
	const [alert, ...later] = cutoffAlerts
		.map((a) => ({
			...a,
			movements: a.movements - (a.cashMovements ?? 0),
			amount: a.amount - (a.cashAmount ?? 0)
		}))
		.filter((a) => a.movements > 0);
	if (alert) {
		const others = later.length
			? ` ${later.length === 1 ? `«${later[0].name}» también tiene` : `Otros ${formatNumber(later.length)} sorteos también tienen`} movimientos sin confirmar antes de su corte.`
			: '';
		tasks.push({
			key: `cutoff-${alert.drawId}`,
			title: `${unconfirmedMovements(alert.movements)} con fecha anterior al corte de «${alert.name}»`,
			detail: `${formatMoney(wholePesos(alert.amount.toFixed(2)))}. ${
				alert.movements === 1 ? 'Confirmarlo' : 'Confirmarlos'
			} antes de congelar el padrón para que ${alert.movements === 1 ? 'cuente' : 'cuenten'} en el sorteo.${others}`,
			target: input.can.viewMovements ? { kind: 'movements' } : null,
			action: input.can.viewMovements ? 'Ver movimientos' : ''
		});
	}
	// SAN-179: money proposed to a pending sale waits until the sale is confirmed.
	const waiting = input.drawAlerts?.pendingSale;
	if (waiting && waiting.movements > 0) {
		tasks.push({
			key: 'pending-sale-movements',
			title: `${plural(waiting.movements, 'movimiento espera', 'movimientos esperan')} una venta pendiente`,
			detail: pendingSaleAlertText(waiting),
			target: input.can.confirmSales
				? { kind: 'pending-sales' }
				: input.can.viewMovements
					? { kind: 'movements' }
					: null,
			action: input.can.confirmSales
				? 'Ver ventas por confirmar'
				: input.can.viewMovements
					? 'Ver movimientos'
					: ''
		});
	}

	if (input.can.viewSettlements && (input.openSettlements ?? 0) > 0) {
		const count = input.openSettlements as number;
		tasks.push({
			key: 'open-settlements',
			title: plural(count, 'rendición abierta', 'rendiciones abiertas'),
			detail:
				count === 1
					? 'Sus pagos quedan confirmados cuando se cierra.'
					: 'Sus pagos quedan confirmados cuando se cierran.',
			target: { kind: 'open-settlements' },
			action: count === 1 ? 'Ver la rendición' : 'Ver rendiciones'
		});
	}

	return tasks;
}

/**
 * A collector's balance for the home: its amount without a sign, and whether the collector owes it
 * (a balance in favour of the institution). The list is of balances in the collector's favour, so
 * only the other direction is said in words; a bare minus sign is never shown. Null when it is zero.
 */
export function balanceWords(balance: string): { amount: string; owes: boolean } | null {
	const negative = balance.trim().startsWith('-');
	const amount = negative ? balance.trim().slice(1) : balance.trim();
	if (!/[1-9]/.test(amount)) return null;
	return { amount, owes: negative };
}

/**
 * An amount rounded to whole pesos (half up, away from zero), as a decimal string. The home is a
 * summary: no figure on it carries cents. Anything that is not an amount is returned as given.
 */
export function wholePesos(value: string): string {
	const text = value.trim();
	const negative = text.startsWith('-');
	const cents = parseMoneyToCents(negative ? text.slice(1) : text);
	if (cents === null) return value;
	const rounded = Math.round(cents / 100) * 100;
	return `${negative && rounded > 0 ? '-' : ''}${centsToDecimalString(rounded)}`;
}
