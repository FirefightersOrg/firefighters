<script lang="ts">
	import { resolve } from '$app/paths';
	import { institutionName } from '$lib/institution';
	import {
		Alert,
		Badge,
		Button,
		Card,
		Checkbox,
		EmptyState,
		Field,
		PageHeader,
		Table,
		Textarea
	} from '$lib/components/ui';
	import type { TableColumn } from '$lib/components/ui/Table.svelte';
	import type { LegacyCampaignRow } from '$lib/domain/legacy-payments';
	import { formatDateTime, formatNumber } from '$lib/format';
	import type { PageProps } from './$types';

	let { data, form }: PageProps = $props();

	const state = $derived(data.state);
	const count = (n: number) => (n ? formatNumber(n) : '—');
	const columns: TableColumn<LegacyCampaignRow & Record<string, unknown>>[] = [
		{ key: 'campaignName', header: 'Campaña', stack: 'primary' },
		{
			key: 'confirmedPayments',
			header: 'Pagos confirmados',
			align: 'right',
			render: (r) => formatNumber(r.confirmedPayments)
		},
		{
			key: 'withoutMovement',
			header: 'Sin movimiento',
			align: 'right',
			render: (r) => count(r.withoutMovement)
		},
		{ key: 'mismatched', header: 'No cuadran', align: 'right', render: (r) => count(r.mismatched) },
		{
			key: 'pendingInSettlement',
			header: 'Pendientes en una rendición',
			align: 'right',
			render: (r) => count(r.pendingInSettlement)
		},
		{
			key: 'collectorDrafts',
			header: 'Enviados sin procesar',
			align: 'right',
			render: (r) => count(r.collectorDrafts)
		},
		{ key: 'ok', header: 'Estado', stack: 'trailing' }
	];
	const total = (
		key: 'withoutMovement' | 'mismatched' | 'pendingInSettlement' | 'collectorDrafts'
	) => state.campaigns.reduce((n, c) => n + c[key], 0);
	/** What is left to do before the cutover, in the order it is usually done. */
	const todo = $derived(
		[
			[
				total('collectorDrafts'),
				'Cobros enviados por cobradores sin procesar: incluirlos o rechazarlos en su rendición.'
			],
			[
				total('pendingInSettlement'),
				'Pagos pendientes en una rendición abierta: cerrar esas rendiciones.'
			],
			[total('withoutMovement'), 'Pagos confirmados sin movimiento: usar «Completar el registro».'],
			[
				total('mismatched'),
				'Pagos cuyo movimiento no suma lo mismo que el pago: revisarlos uno por uno. No se corrigen solos.'
			]
		].filter(([n]) => (n as number) > 0) as [number, string][]
	);
</script>

<svelte:head>
	<title>Registro anterior de pagos - {institutionName()}</title>
</svelte:head>

<PageHeader
	title="Registro anterior de pagos"
	description="Los pagos cargados antes del registro de movimientos. Cada pago confirmado necesita su movimiento antes de cerrar el camino anterior."
	breadcrumbs={[
		{ label: 'Configuración' },
		{ label: 'Movimientos', href: resolve('/configuracion/movimientos') },
		{ label: 'Registro anterior' }
	]}
/>

<div class="flex max-w-[960px] flex-col gap-6">
	{#if form?.message}
		<Alert tone={form.success ? 'success' : 'danger'}>{form.message}</Alert>
	{/if}

	{#if state.enabled}
		<Alert tone="info" title="El camino anterior está habilitado">
			En las rendiciones todavía se puede usar «Registrar pago». Esos pagos reciben su movimiento
			con «Completar el registro».
		</Alert>
	{:else}
		<Alert tone="success" title="El camino anterior está cerrado">
			{state.cutoverAt ? `Desde el ${formatDateTime(state.cutoverAt)}. ` : ''}«Registrar pago» ya no
			funciona en las rendiciones: el efectivo entra por el portal del cobrador y las transferencias
			por Movimientos recibidos.
		</Alert>
	{/if}

	<Table
		{columns}
		rows={state.campaigns as (LegacyCampaignRow & Record<string, unknown>)[]}
		rowKey="campaignId"
		caption="Campañas abiertas"
		stack
	>
		{#snippet cell({ row, column })}
			{#if column.key === 'ok'}
				{#if row.ok}<Badge tone="success">Cuadra</Badge>{:else}<Badge tone="warning"
						>Falta resolver</Badge
					>{/if}
			{:else}
				{column.render ? column.render(row) : row[column.key]}
			{/if}
		{/snippet}
		{#snippet empty()}
			<EmptyState title="No hay campañas abiertas">No hay pagos que pasar al registro.</EmptyState>
		{/snippet}
	</Table>

	{#if todo.length}
		<section aria-labelledby="todo" class="flex flex-col gap-2" data-legacy-todo>
			<h2 id="todo" class="m-0 text-heading-3">Qué falta antes del corte</h2>
			<ul class="m-0 flex list-disc flex-col gap-1 pl-5 text-body">
				{#each todo as [n, text] (text)}
					<li><span class="font-medium tabular-nums">{formatNumber(n)}.</span> {text}</li>
				{/each}
			</ul>
		</section>
	{/if}

	<Card title="Completar el registro" id="backfill">
		<form method="POST" action="?/backfill" class="flex flex-col gap-3">
			<input type="hidden" name="requestKey" value={data.requestKey} />
			<p class="m-0 max-w-[65ch] text-body-sm text-muted">
				Crea el movimiento de cada pago confirmado que todavía no lo tiene. No cambia importes,
				fechas, cuotas ni sorteos. Se puede repetir: solo agrega lo que falta.
			</p>
			<div><Button type="submit">Completar el registro</Button></div>
		</form>
	</Card>

	{#if state.enabled}
		<Card title="Cerrar el camino anterior" id="cutover">
			{#if state.ready}
				<form method="POST" action="?/cutover" class="flex flex-col gap-4">
					<input type="hidden" name="requestKey" value={data.requestKey} />
					<p class="m-0 max-w-[65ch] text-body-sm text-muted">
						Todas las campañas cuadran. Después del corte, «Registrar pago» deja de funcionar en las
						rendiciones y el dinero nuevo entra solo como movimiento. Se puede volver atrás.
					</p>
					<Field label="Motivo" required hint="Queda en el registro de auditoría.">
						<Textarea name="reason" rows={2} required maxlength={1000} />
					</Field>
					<Checkbox
						name="confirm"
						value="yes"
						required
						label="Confirmo que el ciclo de rendición con los dos caminos terminó."
					/>
					<div><Button type="submit" variant="primary">Cerrar el camino anterior</Button></div>
				</form>
			{:else}
				<p class="m-0 max-w-[65ch] text-body-sm text-muted" data-cutover-blocked>
					Se habilita cuando todas las campañas cuadran. Resolver lo que falta y volver a esta
					página.
				</p>
			{/if}
		</Card>
	{:else}
		<Card title="Volver a habilitar el camino anterior" id="restore">
			<form method="POST" action="?/restore" class="flex flex-col gap-4">
				<input type="hidden" name="requestKey" value={data.requestKey} />
				<p class="m-0 max-w-[65ch] text-body-sm text-muted">
					Solo si hay que volver atrás: «Registrar pago» vuelve a funcionar en las rendiciones. Los
					movimientos ya creados se conservan.
				</p>
				<Field label="Motivo" required hint="Queda en el registro de auditoría.">
					<Textarea name="reason" rows={2} required maxlength={1000} />
				</Field>
				<div><Button type="submit">Volver a habilitar</Button></div>
			</form>
		</Card>
	{/if}
</div>
