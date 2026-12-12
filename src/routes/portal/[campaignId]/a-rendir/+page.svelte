<script lang="ts">
	import { institutionName } from '$lib/institution';
	import { resolve } from '$app/paths';
	import {
		Alert,
		Badge,
		BondNumber,
		Disclosure,
		EmptyState,
		Money,
		PageHeader,
		Row,
		RowList
	} from '$lib/components/ui';
	import { centsToDecimalString, parseMoneyInput } from '$lib/domain/money';
	import { bondLabel, CLAIM_STATUS, CLAIM_STATUS_ORDER, claimStatus } from '$lib/portal/labels';
	import { formatDate, formatMoney, formatTime } from '$lib/format';
	import type { PageProps } from './$types';

	/**
	 * «A rendir» (S1-13): what the collector has to hand in, and where each transfer notice stands.
	 * The total of cash held leads the page, because it is what the collector brings to the station;
	 * the rows follow oldest first, each with how long it has been held.
	 */
	let { data }: PageProps = $props();

	const plural = (n: number, one: string, many: string) => (n === 1 ? `1 ${one}` : `${n} ${many}`);
	const totalCents = $derived(
		data.cash.reduce((sum, row) => sum + (parseMoneyInput(row.amount) ?? 0), 0)
	);
	const oldest = $derived(data.cash[0]);
	const overdue = $derived(data.cash.filter((row) => row.overdue));
	const held = (days: number) =>
		days <= 0
			? 'en mi poder desde hoy'
			: days === 1
				? 'en mi poder desde ayer'
				: `en mi poder hace ${days} días`;
	const bondOf = (numbers: number[], digits: number) => bondLabel(numbers, digits);
	const saleHref = (saleId: string) =>
		resolve('/portal/[campaignId]/ventas/[saleId]', { campaignId: data.campaign.id, saleId });

	/** A notice sent with only the day of the transfer keeps it at midnight: no time is shown then. */
	const when = (paidAt: string | null) => {
		if (!paidAt) return '';
		const time = formatTime(paidAt);
		return time === '00:00'
			? `del ${formatDate(paidAt)}`
			: `del ${formatDate(paidAt)} a las ${time}`;
	};
	const claimTitle = (claim: (typeof data.claims)[number]) =>
		claim.operationNumber
			? `Operación ${claim.operationNumber}`
			: `Transferencia ${when(claim.paidAt)}`;
	const installments = (numbers: number[]) =>
		numbers.length === 1 ? `cuota ${numbers[0]}` : `cuotas ${numbers.join(', ')}`;
	const waiting = $derived(
		data.claims.filter((claim) => ['open', 'matched', 'in_review'].includes(claim.status)).length
	);
</script>

{#snippet noCash()}
	<EmptyState title="No hay efectivo para rendir">
		Cada cobro en efectivo aparece acá hasta que se entrega en una rendición.
	</EmptyState>
{/snippet}

{#snippet noClaims()}
	<EmptyState title="No hay transferencias avisadas en esta campaña">
		Para avisar una, abrir «Cobrar» en la cuota y elegir «Transferencia».
	</EmptyState>
{/snippet}

<svelte:head><title>A rendir - {institutionName()}</title></svelte:head>

<PageHeader
	title="A rendir"
	description="El efectivo cobrado que todavía no se entregó, y las transferencias avisadas."
	breadcrumbs={[{ label: 'Mi portal', href: resolve('/portal') }, { label: 'A rendir' }]}
/>

<div class="max-w-[720px] space-y-10">
	{#if !data.collector}
		<EmptyState title="Sin cobrador vinculado">
			El usuario no está vinculado a un cobrador. Pedir a un administrador que lo vincule.
		</EmptyState>
	{:else}
		<section aria-labelledby="cash-title" data-cash-held>
			<h2 id="cash-title" class="m-0 text-heading-3 text-text">Efectivo en mi poder</h2>
			<p
				class="m-0 mt-2 font-figure text-[40px] leading-[48px] text-text tabular-nums"
				data-cash-total
			>
				{formatMoney(centsToDecimalString(totalCents), { decimals: 'always' })}
			</p>
			{#if oldest}
				<p class="m-0 mt-1 text-body text-muted">
					{plural(data.cash.length, 'cobro', 'cobros')}. El más viejo está {held(oldest.daysHeld)}.
				</p>
			{/if}
			{#if overdue.length}
				<div class="mt-4">
					<Alert
						tone="warning"
						title={`${plural(overdue.length, 'cobro pasó', 'cobros pasaron')} el plazo para rendir`}
					>
						Hay que entregar ese efectivo en el cuartel lo antes posible. Administración ve el mismo
						plazo.
					</Alert>
				</div>
			{/if}

			<div class="mt-4">
				<RowList
					label="Efectivo en mi poder, del más viejo al más nuevo"
					empty={data.cash.length ? undefined : noCash}
				>
					{#each data.cash as row (row.id)}
						<Row title={`Cobrado el ${formatDate(row.declaredDate)}`}>
							{#snippet lead()}
								{#if row.bondNumbers.length}
									<BondNumber number={bondOf(row.bondNumbers, row.numberDigits)} size="md" />
								{/if}
							{/snippet}
							{#snippet meta()}
								{#if row.overdue}
									<Badge tone="danger" dot>Pasó el plazo</Badge>
								{/if}
								<Badge tone={row.status === 'Confirmado' ? 'success' : 'info'} dot
									>{row.status === 'Confirmado' ? 'Confirmado' : 'Sin confirmar'}</Badge
								>
								<span class={row.overdue ? 'text-danger-text' : ''}>{held(row.daysHeld)}</span>
							{/snippet}
							{#snippet trailing()}
								<Money value={row.amount} class="text-body font-medium" />
							{/snippet}
						</Row>
					{/each}
				</RowList>
			</div>
			{#if data.cash.length}
				<p class="m-0 mt-3 text-body-sm text-muted">
					«Confirmado» quiere decir que el pago ya cuenta en la cuota. Igual hay que entregar el
					efectivo: deja de figurar acá cuando lo incluyen en una rendición.
				</p>
			{/if}
		</section>

		<section aria-labelledby="claims-title" data-transfer-claims>
			<div class="flex items-baseline justify-between gap-3 border-b border-border-strong pb-2">
				<h2 id="claims-title" class="m-0 text-heading-3 text-text">Transferencias avisadas</h2>
				{#if waiting}
					<p class="m-0 text-body-sm text-muted">
						{plural(waiting, 'sin confirmar', 'sin confirmar')}
					</p>
				{/if}
			</div>
			<RowList
				label="Transferencias avisadas, de la más nueva a la más vieja"
				empty={data.claims.length ? undefined : noClaims}
			>
				{#each data.claims as claim (claim.id)}
					{@const state = claimStatus(claim.status)}
					<Row title={claimTitle(claim)} href={saleHref(claim.saleId)}>
						{#snippet lead()}
							{#if claim.bondNumber !== null}
								<BondNumber number={claim.bondNumber} digits={claim.numberDigits} size="md" />
							{/if}
						{/snippet}
						{#snippet meta()}
							<Badge tone={state.tone} dot>{state.label}</Badge>
							<span
								>{[
									claim.installmentNumbers.length ? installments(claim.installmentNumbers) : '',
									claim.operationNumber ? when(claim.paidAt) : ''
								]
									.filter(Boolean)
									.join(', ')}</span
							>
						{/snippet}
						{#snippet trailing()}
							{#if claim.amount !== null}
								<Money value={claim.amount} class="text-body font-medium" />
							{/if}
						{/snippet}
					</Row>
				{/each}
			</RowList>
			{#if data.claims.length}
				<div class="mt-3">
					<Disclosure summary="Qué quiere decir cada estado">
						<dl class="m-0 space-y-2">
							{#each CLAIM_STATUS_ORDER as key (key)}
								<div>
									<dt class="text-body font-medium text-text">{CLAIM_STATUS[key].label}</dt>
									<dd class="m-0 text-body-sm text-muted">{CLAIM_STATUS[key].next}</dd>
								</div>
							{/each}
						</dl>
					</Disclosure>
				</div>
			{/if}
		</section>
	{/if}
</div>
