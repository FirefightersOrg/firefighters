import { error, fail, redirect } from '@sveltejs/kit';
import type { Actions, PageServerLoad } from './$types';
import {
	getMySale,
	listMySaleInstallments,
	listMySalePayments,
	listMySaleReserved,
	listMySaleSubmissions
} from '$lib/server/repositories/portal';
import { loadFailed, requireSalesViewer, requireUuid } from '$lib/server/portal/route';
import { requireOwnCollector } from '$lib/server/auth/own-collector';
import { hasPermissionIn } from '$lib/server/auth/permissions';
import {
	COLLECTOR_NOTE_MAX,
	OPERATION_NUMBER_MAX,
	submitCollectorPayment,
	submitTransferClaim
} from '$lib/server/services/collector-payments';
import { SettlementServiceError } from '$lib/server/services/settlements';
import { centsToDecimalString, parseMoneyInput } from '$lib/domain/money';
import { PAYMENT_METHODS } from '$lib/domain/payments';
import { buenosAiresToday } from '$lib/portal/labels';
import { GENERIC_ERROR_MESSAGE } from '$lib/copy';

export const load: PageServerLoad = async ({ locals, params, url }) => {
	const collector = await requireSalesViewer(locals, url);
	if (!collector) error(404, { message: 'Venta no encontrada.' });
	const campaignId = requireUuid(params.campaignId, 'Campaña no encontrada.');
	const saleId = requireUuid(params.saleId, 'Venta no encontrada.');
	const sale = await getMySale(locals.supabase, saleId);
	if (sale.error) loadFailed(locals, 'la venta', sale.error);
	// Someone else's sale (or none) answers exactly like a missing one.
	if (!sale.data || sale.data.campaignId !== campaignId)
		error(404, { message: 'Venta no encontrada.' });
	const [installments, payments, submissions, reserved] = await Promise.all([
		listMySaleInstallments(locals.supabase, saleId),
		listMySalePayments(locals.supabase, saleId),
		listMySaleSubmissions(locals.supabase, saleId),
		listMySaleReserved(locals.supabase, saleId)
	]);
	if (installments.error) loadFailed(locals, 'las cuotas', installments.error);
	if (payments.error) loadFailed(locals, 'los pagos', payments.error);
	if (submissions.error) loadFailed(locals, 'los cobros enviados', submissions.error);
	if (reserved.error) loadFailed(locals, 'los cobros enviados', reserved.error);
	const submissionIds = new Set((submissions.data ?? []).map((x) => x.id));
	const review = await locals.supabase.rpc('portal_sale_review', { p_sale_id: saleId });
	if (review.error) loadFailed(locals, 'la revisión de la venta', review.error);
	return {
		rejectionReason:
			(review.data as { rejection_reason: string | null }[] | null)?.[0]?.rejection_reason ?? null,
		collector,
		sale: sale.data,
		installments: installments.data,
		// Collections the collector sent are listed (with their state) under "Cobros enviados", not twice.
		payments: (payments.data ?? []).filter((p) => !submissionIds.has(p.id)),
		submissions: submissions.data,
		/** Balance already covered by unconfirmed drafts, per installment id. */
		reserved: reserved.data,
		/** Only an active collector registers collections on an active sale. */
		canRegister:
			hasPermissionIn(locals.permissions, 'payment.create_own') &&
			collector.status === 'active' &&
			sale.data.saleStatus === 'active',
		today: buenosAiresToday(),
		/** One key per page load: a double click reuses it, so the database answers with the same payment. */
		requestKey: crypto.randomUUID(),
		noteMax: COLLECTOR_NOTE_MAX,
		/** `cash`, `transfer` or null: what the last submission was, to say what happens next. */
		submitted: (['1', 'efectivo'].includes(url.searchParams.get('enviado') ?? '')
			? 'cash'
			: url.searchParams.get('enviado') === 'transferencia'
				? 'transfer'
				: null) as 'cash' | 'transfer' | null
	};
};

const field = (f: FormData, name: string) => String(f.get(name) ?? '').trim();

export const actions: Actions = {
	/** "Registrar cobro": the collector comes from the session, never from the form. */
	registrar: async ({ request, locals, params, url }) => {
		const collector = await requireOwnCollector(
			locals,
			url.pathname + url.search,
			'payment.create_own'
		);
		const saleId = requireUuid(params.saleId, 'Venta no encontrada.');
		const f = await request.formData();
		const values = {
			installmentId: field(f, 'installmentId'),
			amount: field(f, 'amount'),
			paymentMethod: field(f, 'paymentMethod'),
			paymentDate: field(f, 'paymentDate'),
			note: field(f, 'note'),
			operationNumber: field(f, 'operationNumber'),
			paidTime: field(f, 'paidTime'),
			applications: ''
		};
		// SAN-222: a transfer that covers several installments sends one id and one amount per installment.
		const appIds = f.getAll('appInstallmentId').map((v) => String(v).trim());
		const appAmounts = f.getAll('appAmount').map((v) => String(v).trim());
		values.applications = JSON.stringify(
			appIds.map((id, i) => ({ id, amount: appAmounts[i] ?? '' }))
		);
		const requestKey = /^[0-9a-f-]{36}$/i.test(field(f, 'requestKey'))
			? field(f, 'requestKey')
			: null;
		const failure = (status: number, message: string, errors: Record<string, string[]> = {}) =>
			fail(status, {
				form: 'registrar',
				installmentId: values.installmentId,
				values,
				errors,
				message
			});
		if (!collector || collector.status !== 'active')
			return failure(403, 'La cuenta de cobrador no está activa.');
		const errors: Record<string, string[]> = {};
		const cents = parseMoneyInput(values.amount);
		if (cents === null || cents <= 0) errors.amount = ['Ingresar un importe mayor que cero.'];
		if (!(PAYMENT_METHODS as readonly string[]).includes(values.paymentMethod))
			errors.paymentMethod = ['Elegir efectivo o transferencia.'];
		const today = buenosAiresToday();
		if (!/^\d{4}-\d{2}-\d{2}$/.test(values.paymentDate))
			errors.paymentDate = ['Ingresar la fecha del cobro.'];
		else if (values.paymentDate > today)
			errors.paymentDate = ['La fecha del cobro no puede ser futura.'];
		const transfer = values.paymentMethod === 'transfer';
		if (transfer) {
			if ([...values.operationNumber].length > OPERATION_NUMBER_MAX)
				errors.operationNumber = [`El número admite hasta ${OPERATION_NUMBER_MAX} caracteres.`];
			if (values.paidTime && !/^([01]\d|2[0-3]):[0-5]\d$/.test(values.paidTime))
				errors.paidTime = ['Escribir la hora como 14:30.'];
			else if (!values.operationNumber && !values.paidTime)
				errors.paidTime = ['Escribir la hora del comprobante, o el número de operación.'];
		} else if ([...values.note].length > COLLECTOR_NOTE_MAX)
			errors.note = [`La nota admite hasta ${COLLECTOR_NOTE_MAX} caracteres.`];
		let applications: { installmentId: string; amount: string }[] | undefined;
		if (transfer && appIds.length > 0) {
			const parsed = appIds.map((id, i) => ({ id, cents: parseMoneyInput(appAmounts[i] ?? '') }));
			if (
				appIds.length !== appAmounts.length ||
				new Set(parsed.map((x) => x.id)).size !== parsed.length ||
				!parsed.some((x) => x.id === values.installmentId) ||
				parsed.some((x) => x.cents === null || x.cents <= 0)
			)
				errors.amount = ['Revisar el reparto entre las cuotas.'];
			else if (cents !== null && parsed.reduce((n, x) => n + (x.cents ?? 0), 0) !== cents)
				errors.amount = ['Las cuotas deben sumar el importe de la transferencia.'];
			else
				applications = parsed.map((x) => ({
					installmentId: x.id,
					amount: centsToDecimalString(x.cents!)
				}));
		}
		if (Object.keys(errors).length) return failure(400, 'Revisar los campos marcados.', errors);

		const ctx = {
			requestId: requestKey ?? locals.requestId,
			permissions: locals.permissions ?? null
		};
		if (transfer) {
			try {
				await submitTransferClaim(
					locals.supabase,
					{
						saleId,
						installmentId: values.installmentId,
						amount: centsToDecimalString(cents!),
						applications,
						operationNumber: values.operationNumber || undefined,
						paidDate: values.paymentDate,
						paidTime: values.paidTime || undefined
					},
					ctx
				);
			} catch (e) {
				const err = e instanceof SettlementServiceError ? e : null;
				return failure(err?.status ?? 500, err?.message ?? GENERIC_ERROR_MESSAGE);
			}
			redirect(303, `/portal/${params.campaignId}/ventas/${saleId}?enviado=transferencia`);
		}

		try {
			await submitCollectorPayment(
				locals.supabase,
				{
					saleId,
					installmentId: values.installmentId,
					amount: centsToDecimalString(cents!),
					paymentMethod: 'cash',
					paymentDate: values.paymentDate,
					note: values.note || undefined
				},
				ctx
			);
		} catch (e) {
			const err = e instanceof SettlementServiceError ? e : null;
			return failure(err?.status ?? 500, err?.message ?? GENERIC_ERROR_MESSAGE);
		}
		// `redirect` throws: keep it outside the try block.
		redirect(303, `/portal/${params.campaignId}/ventas/${saleId}?enviado=efectivo`);
	}
};
