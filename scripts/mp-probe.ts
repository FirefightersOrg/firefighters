/**
 * READ-ONLY Mercado Pago probe. Never writes to any database.
 *
 *   pnpm exec tsx scripts/mp-probe.ts --from 2026-12-01T00:00:00-03:00 --to 2026-12-02T00:00:00-03:00
 *   pnpm exec tsx scripts/mp-probe.ts --id 123456789
 *   --account-user-id <mp user id>  needed for the normalize line (without it every payment is refused).
 *   Optional: --raw-out <file>  writes the FULL raw JSON (contains personal data of third parties; default off).
 *
 * MP_ACCESS_TOKEN comes from the environment or from ~/.config/firefighters/mercadopago.env (dotenv).
 * The token is never printed. Payer-related values are masked (names -> initials, numbers -> last 3 digits).
 */
import { existsSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { parseArgs } from 'node:util';
import {
	createMercadoPagoClient,
	type MpPayment
} from '../src/lib/server/movement-sources/mercadopago/client';
import { createMercadoPagoSource } from '../src/lib/server/movement-sources/mercadopago/source';

export function maskValue(key: string, v: unknown): string {
	if (v === null || v === undefined) return 'missing';
	if (typeof v === 'object')
		return Array.isArray(v) ? `array(${v.length})` : `object(${Object.keys(v).join(',')})`;
	const s = String(v).trim();
	if (!s) return 'empty';
	if (/\d/.test(s) && /^[\d\-.\s]+$/.test(s)) return `***${s.replace(/\D/g, '').slice(-3)}`;
	if (/name|holder|long_name/i.test(key)) {
		return s
			.split(/\s+/)
			.map((w) => `${w[0]}.`)
			.join(' ');
	}
	if (/alias|email|cbu|cvu|identification|number|id$/i.test(key)) return `***${s.slice(-3)}`;
	return `text(${s.length} chars)`;
}

const SENSITIVE = /name|identification|cbu|cvu|alias|email|holder|document/i;

/** Every leaf under `payer`, `bank_info`, `additional_info`, plus any leaf whose key looks personal. */
export function collectPersonalFields(p: MpPayment): [string, string][] {
	const out: [string, string][] = [];
	const walk = (path: string, v: unknown, force: boolean) => {
		if (v && typeof v === 'object' && !Array.isArray(v)) {
			for (const [k, c] of Object.entries(v)) walk(`${path}.${k}`, c, force);
			return;
		}
		if (Array.isArray(v)) {
			v.forEach((c, i) => walk(`${path}[${i}]`, c, force));
			return;
		}
		const key = path.split('.').pop() ?? path;
		if (force || SENSITIVE.test(key)) out.push([path, maskValue(key, v)]);
	};
	walk('payer', p.payer, true);
	walk(
		'point_of_interaction.transaction_data.bank_info',
		p.point_of_interaction?.transaction_data?.bank_info,
		true
	);
	walk('additional_info', p.additional_info, true);
	out.push(['description', maskValue('description', p.description)]);
	for (const k of ['transaction_details', 'metadata', 'card', 'collector_id']) {
		walk(k, (p as Record<string, unknown>)[k], false);
	}
	return out;
}

function describePayment(p: MpPayment, receivingAccount?: string, accountUserId?: string) {
	const n = (v: unknown) => (v === undefined || v === null ? 'missing' : String(v));
	console.log(`\n=== payment ${n(p.id)} ===`);
	console.log(
		`status=${n(p.status)} (${n(p.status_detail)}) operation_type=${n(p.operation_type)}`
	);
	console.log(
		`payment_type_id=${n(p.payment_type_id)} payment_method_id=${n(p.payment_method_id)} poi.type=${n(p.point_of_interaction?.type)} poi.sub_type=${n(p.point_of_interaction?.sub_type)}`
	);
	const fees = (p.fee_details ?? []).map((f) => `${f.type}:${f.amount}`).join(', ') || 'none';
	console.log(
		`amount=${n(p.transaction_amount)} ${n(p.currency_id)} refunded=${n(p.transaction_amount_refunded)} net=${n(p.net_received_amount)} fees=[${fees}]`
	);
	console.log(
		`date_created=${n(p.date_created)} date_approved=${n(p.date_approved)} money_release_date=${n(p.money_release_date)}`
	);
	console.log(
		`candidate ids: transaction_details.bank_transfer_id=${n(p.transaction_details?.bank_transfer_id)} ` +
			`transaction_details.external_resource_url=${p.transaction_details?.external_resource_url ? 'present' : 'missing'} ` +
			`transaction_data.e2e_id=${n(p.point_of_interaction?.transaction_data?.e2e_id)}`
	);
	const sameId = p.payer?.id != null && String(p.payer.id) === String(p.collector_id);
	console.log(
		`payer.id == collector_id (payer is the receiving account): ${sameId ? 'YES' : 'no'}`
	);
	console.log('personal/payer fields (masked):');
	for (const [path, state] of collectPersonalFields(p)) console.log(`  ${path}: ${state}`);
	const source = createMercadoPagoSource({
		client: {
			getPayment: async () => null,
			searchPayments: async () => ({ results: [], paging: { total: 0, offset: 0, limit: 0 } })
		},
		webhookSecret: 'unused-in-probe',
		receivingAccount,
		accountUserId
	});
	const r = source.normalize({ payment: p, provenance: 'fetched' });
	if (r.ok) {
		const m = r.movement;
		console.log(
			`normalize: OK ref=${m.sourceRef} direction=${m.direction} gross=${m.grossAmount} ${m.currency} fee=${m.providerFee ?? '-'} paidAt=${m.paidAt} ` +
				`op=${m.operationNumber ? maskValue('number', m.operationNumber) : '-'} verification=${m.verification} ` +
				`payer=${
					m.payer
						? Object.entries(m.payer)
								.map(([k, v]) => `${k}=${v ? maskValue(k, v) : 'missing'}`)
								.join(' ')
						: 'none'
				}`
		);
	} else {
		console.log(`normalize: SKIPPED reason=${r.reason}`);
	}
}

async function main() {
	const { values } = parseArgs({
		options: {
			from: { type: 'string' },
			to: { type: 'string' },
			id: { type: 'string' },
			'raw-out': { type: 'string' },
			'receiving-account': { type: 'string' },
			'account-user-id': { type: 'string' }
		}
	});
	const envFile = join(homedir(), '.config/firefighters/mercadopago.env');
	if (!process.env.MP_ACCESS_TOKEN && existsSync(envFile)) process.loadEnvFile(envFile);
	const token = process.env.MP_ACCESS_TOKEN;
	if (!token) throw new Error(`MP_ACCESS_TOKEN is not set (environment or ${envFile})`);
	if (!values.id && !(values.from && values.to))
		throw new Error('Use --id <paymentId> or --from <ISO> --to <ISO>');

	const client = createMercadoPagoClient({ accessToken: token });
	const payments: MpPayment[] = [];
	if (values.id) {
		const p = await client.getPayment(values.id);
		if (!p) throw new Error('Payment not found');
		payments.push(p);
	} else {
		const from = new Date(values.from!);
		const to = new Date(values.to!);
		if (Number.isNaN(+from) || Number.isNaN(+to)) throw new Error('--from/--to must be ISO dates');
		for (let offset = 0; ;) {
			const page = await client.searchPayments({ from, to, offset, limit: 50 });
			payments.push(...page.results);
			offset = page.paging.offset + page.results.length;
			if (page.results.length === 0 || offset >= page.paging.total) break;
		}
	}
	console.log(`${payments.length} payment(s). READ-ONLY: nothing is written to any database.`);
	for (const p of payments)
		describePayment(p, values['receiving-account'], values['account-user-id']);
	if (values['raw-out']) {
		writeFileSync(values['raw-out'], JSON.stringify(payments, null, 2), { mode: 0o600 });
		console.warn(
			`\nWARNING: ${values['raw-out']} contains the full raw JSON, with personal data of third parties. Delete it when done.`
		);
	}
}

if (process.argv[1] && import.meta.url === new URL(`file://${process.argv[1]}`).href) {
	main().catch((e) => {
		console.error(e instanceof Error ? e.message : e);
		process.exit(1);
	});
}
