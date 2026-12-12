<script lang="ts">
	import { resolve } from '$app/paths';
	import {
		Badge,
		Button,
		EmptyState,
		Money,
		PageHeader,
		Pagination,
		Row,
		RowList,
		StatusBadge
	} from '$lib/components/ui';
	import { formatDate, formatDateTime } from '$lib/format';
	import {
		INBOX_FILTERS,
		INBOX_FILTER_LABELS,
		MOVEMENT_METHOD_LABELS,
		MOVEMENT_SOURCE_LABELS,
		type InboxFilter,
		type InboxRow
	} from '$lib/domain/movements';
	import { INBOX_PAGE_SIZE } from '$lib/movements-page';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();

	const base = $derived(resolve('/campaigns/[id]/movimientos', { id: data.campaign.id }));
	const filterHref = (filter: InboxFilter) =>
		filter === 'pending' ? base : `${base}?estado=${filter}`;
	const pageHref = (page: number) =>
		`${base}?${new URLSearchParams({ ...(data.filter === 'pending' ? {} : { estado: data.filter }), page: String(page) })}`;
	const detailHref = (row: InboxRow) =>
		resolve('/campaigns/[id]/movimientos/[movementId]', {
			id: data.campaign.id,
			movementId: row.movement_id
		});

	/** «Hoy», «Ayer», «Hace 12 días»: the age is what orders the inbox. */
	const waiting = (days: number) => (days <= 0 ? 'Hoy' : days === 1 ? 'Ayer' : `Hace ${days} días`);
	const paidOn = (row: InboxRow) =>
		row.paid_at_precision === 'date_only' ? formatDate(row.paid_at) : formatDateTime(row.paid_at);
	/** The second line says where the money came from and what identifies it. */
	const origin = (row: InboxRow) =>
		[
			row.source === 'collector_cash' && row.collector_name
				? `Efectivo de ${row.collector_name}`
				: `${MOVEMENT_METHOD_LABELS[row.method]}, ${MOVEMENT_SOURCE_LABELS[row.source].toLowerCase()}`,
			row.operation_number ? `operación ${row.operation_number}` : null,
			row.bond_numbers.length
				? `${row.bond_numbers.length === 1 ? 'bono' : 'bonos'} ${row.bond_numbers.join(', ')}`
				: null
		]
			.filter(Boolean)
			.join(', ');
</script>

<svelte:head><title>Movimientos recibidos - {data.campaign.name}</title></svelte:head>

<PageHeader
	title="Movimientos recibidos"
	description="La plata que entró y todavía necesita a alguien: identificarla, confirmarla o resolver lo que sobra."
	breadcrumbs={[
		{ label: data.campaign.name, href: resolve('/campaigns/[id]', { id: data.campaign.id }) },
		{ label: 'Movimientos recibidos' }
	]}
>
	{#snippet actions()}
		{#if data.canCreate}
			<Button
				variant="primary"
				href={resolve('/campaigns/[id]/movimientos/nuevo', { id: data.campaign.id })}
				>Cargar transferencia</Button
			>
		{/if}
	{/snippet}
</PageHeader>

<nav aria-label="Filtrar movimientos" class="mb-5 flex flex-wrap gap-2">
	{#each INBOX_FILTERS as filter (filter)}
		<!-- The base path is resolved; only the filter goes in the query string. -->
		<!-- eslint-disable svelte/no-navigation-without-resolve -->
		<a
			href={filterHref(filter)}
			aria-current={data.filter === filter ? 'page' : undefined}
			class="inline-flex min-h-touch items-center gap-1.5 rounded-full px-3 text-body-sm focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-focus lg:min-h-control-md {data.filter ===
			filter
				? 'bg-primary text-on-primary'
				: 'bg-surface-sunken text-text hover:bg-surface-hover'}"
		>
			{INBOX_FILTER_LABELS[filter]}
			<span class="tabular-nums {data.filter === filter ? '' : 'text-muted'}"
				>{data.counts[filter]}</span
			>
		</a>
		<!-- eslint-enable svelte/no-navigation-without-resolve -->
	{/each}
</nav>

{#snippet emptyInbox()}
	<EmptyState
		title={data.filter === 'pending'
			? 'No hay movimientos pendientes'
			: `No hay movimientos en «${INBOX_FILTER_LABELS[data.filter]}»`}
		icon="inbox"
	>
		{#if data.filter === 'pending'}
			Cuando entre una transferencia o un cobrador registre efectivo, aparece acá.
		{:else}
			<a class="underline" href={base}>Ver todos los pendientes</a>
		{/if}
	</EmptyState>
{/snippet}

<RowList label="Movimientos pendientes" empty={data.items.length ? undefined : emptyInbox}>
	{#each data.items as row (row.movement_id)}
		<Row title={waiting(row.waiting_days)} href={detailHref(row)}>
			{#snippet lead()}
				<span class="inline-block w-[6.5rem] font-figure text-heading-2 tabular-nums sm:w-32"
					><Money value={row.gross_amount} /></span
				>
			{/snippet}
			{#snippet meta()}
				<span class="text-body-sm text-muted">Pagado el {paidOn(row)}. {origin(row)}</span>
				<span class="flex flex-wrap gap-1.5">
					<StatusBadge kind="movement" status={row.status} />
					{#if row.needs_review}<Badge tone="danger">A revisar</Badge>{/if}
					{#if row.weak_match}<Badge tone="warning">Coincidencia débil</Badge>{/if}
					{#if row.has_suggestion && row.status === 'unidentified'}<Badge tone="info"
							>Hay una sugerencia</Badge
						>{/if}
				</span>
			{/snippet}
			{#snippet trailing()}
				{#if row.remainder > 0 && row.remainder < row.gross_amount}
					<span class="text-body-sm text-muted">Resta <Money value={row.remainder} /></span>
				{/if}
			{/snippet}
		</Row>
	{/each}
</RowList>

<Pagination
	page={data.page}
	pageCount={Math.max(1, Math.ceil(data.total / INBOX_PAGE_SIZE))}
	hrefFor={pageHref}
/>
