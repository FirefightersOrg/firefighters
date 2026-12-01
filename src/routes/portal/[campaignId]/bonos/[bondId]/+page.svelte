<script lang="ts">
	import { institutionName } from '$lib/institution';
	import { resolve } from '$app/paths';
	import {
		Button,
		Alert,
		Card,
		EmptyState,
		PageHeader,
		StatusBadge,
		Table,
		type TableColumn
	} from '$lib/components/ui';
	import { DELIVERY_NOTE_REASON_LABELS, deliveryNoteLabel } from '$lib/domain/deliveries';
	import { formatDateTime, formatMoney } from '$lib/format';
	import type { PageProps } from './$types';

	/** Reduced, read-only view of one own bond: no buyer or payment data. */
	let { data }: PageProps = $props();

	const ASSIGNMENT_TYPE_LABELS = {
		delivery: 'Entrega',
		return: 'Devolución',
		reassignment: 'Reasignación',
		lost: 'Extravío'
	} as const;

	const bond = $derived(data.bond);
	const listHref = $derived(
		resolve('/portal/[campaignId]/bonos', { campaignId: data.campaign.id })
	);
	const join = (values: string[]) => (values.length ? values.join(', ') : '—');
	const printHref = (noteId: string) =>
		resolve('/portal/[campaignId]/remitos/[deliveryNoteId]/imprimir', {
			campaignId: data.campaign.id,
			deliveryNoteId: noteId
		});

	type AssignmentRow = (typeof data.assignments)[number] & Record<string, unknown>;
	type NoteRow = (typeof data.notes)[number] & Record<string, unknown>;
	const assignmentColumns: TableColumn<AssignmentRow>[] = [
		{ key: 'type', header: 'Movimiento', stack: 'primary' },
		{ key: 'status', header: 'Estado', stack: 'trailing' },
		{ key: 'assignedAt', header: 'Fecha', stack: 'secondary' },
		{ key: 'returnedAt', header: 'Devuelto' },
		{ key: 'note', header: 'Remito' }
	];
	const noteColumns: TableColumn<NoteRow>[] = [
		{ key: 'note', header: 'Remito', stack: 'primary' },
		{ key: 'status', header: 'Estado', stack: 'trailing' },
		{ key: 'issuedAt', header: 'Emitido', stack: 'secondary' },
		{ key: 'reason', header: 'Motivo' },
		{ key: 'print', header: 'Versión imprimible', stack: 'secondary' }
	];
</script>

<svelte:head>
	<title>Bono {join(bond.baseNumbers)} - {institutionName()}</title>
</svelte:head>

<PageHeader
	title={`Bono ${join(bond.baseNumbers)}`}
	description={`Campaña ${data.campaign.name}`}
	breadcrumbs={[
		{ label: 'Mi portal', href: resolve('/portal') },
		{ label: 'Mis bonos', href: listHref },
		{ label: `Bono ${join(bond.baseNumbers)}` }
	]}
/>

<div class="flex flex-col gap-6">
	{#if data.canSell}<div>
			<Button
				variant="primary"
				href={`${resolve('/portal/[campaignId]/ventas/nueva', { campaignId: data.campaign.id })}?bono=${bond.id}`}
				>Registrar venta</Button
			>
		</div>{/if}
	{#if bond.pendingSaleId}<Alert tone="warning" title="Pendiente de confirmación"
			>Este bono está reservado por una venta enviada. <a
				class="underline"
				href={resolve('/portal/[campaignId]/ventas/[saleId]', {
					campaignId: data.campaign.id,
					saleId: bond.pendingSaleId
				})}>Ver venta</a
			></Alert
		>{/if}
	<Card title="Datos del bono">
		<dl class="m-0 grid grid-cols-1 gap-4 sm:grid-cols-3">
			<div>
				<dt class="text-label text-muted">Tipo</dt>
				<dd class="m-0">{bond.typeLabel}</dd>
			</div>
			<div>
				<dt class="text-label text-muted">Número base</dt>
				<dd class="m-0 font-mono">{join(bond.baseNumbers)}</dd>
			</div>
			<div>
				<dt class="text-label text-muted">Número asociado</dt>
				<dd class="m-0 font-mono">{join(bond.associatedNumbers)}</dd>
			</div>
			<div>
				<dt class="text-label text-muted">Estado comercial</dt>
				<dd class="m-0"><StatusBadge kind="bondCommercial" status={bond.commercialStatus} /></dd>
			</div>
			<div>
				<dt class="text-label text-muted">Estado financiero</dt>
				<dd class="m-0"><StatusBadge kind="bondFinancial" status={bond.financialStatus} /></dd>
			</div>
			<div>
				<dt class="text-label text-muted">Valor</dt>
				<dd class="m-0 tabular-nums">{formatMoney(bond.totalValue)}</dd>
			</div>
		</dl>
	</Card>

	<Card title="Historial de asignaciones">
		<Table
			columns={assignmentColumns}
			rows={data.assignments as AssignmentRow[]}
			caption="Historial de asignaciones"
			stack
		>
			{#snippet cell({ row, column })}
				{#if column.key === 'type'}
					{ASSIGNMENT_TYPE_LABELS[row.assignmentType]}
				{:else if column.key === 'status'}
					<StatusBadge kind="assignment" status={row.status} />
				{:else if column.key === 'assignedAt'}
					{formatDateTime(row.assignedAt)}
				{:else if column.key === 'returnedAt'}
					{formatDateTime(row.returnedAt)}
				{:else}
					{row.noteNumber === null ? '—' : deliveryNoteLabel(row.noteNumber)}
				{/if}
			{/snippet}
			{#snippet empty()}
				<EmptyState title="Sin movimientos">Este bono todavía no tiene historial.</EmptyState>
			{/snippet}
		</Table>
	</Card>

	<Card title="Remitos recibidos">
		<Table columns={noteColumns} rows={data.notes as NoteRow[]} caption="Remitos recibidos" stack>
			{#snippet cell({ row, column })}
				{#if column.key === 'note'}
					{deliveryNoteLabel(row.noteNumber)}
				{:else if column.key === 'reason'}
					{DELIVERY_NOTE_REASON_LABELS[row.reason]}
				{:else if column.key === 'status'}
					<StatusBadge kind="deliveryNote" status={row.status} />
				{:else if column.key === 'issuedAt'}
					{formatDateTime(row.issuedAt)}
				{:else}
					<a
						href={printHref(row.id)}
						class="rounded-sm text-primary underline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-focus"
						>Ver remito</a
					>
				{/if}
			{/snippet}
			{#snippet empty()}
				<EmptyState title="Sin remitos">No hay remitos de entrega para este bono.</EmptyState>
			{/snippet}
		</Table>
	</Card>
</div>
