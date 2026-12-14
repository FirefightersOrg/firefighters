<script lang="ts">
	import { resolve } from '$app/paths';
	import { BondNumber, EmptyState, PageHeader, Pagination, Row, RowList } from '$lib/components/ui';
	import { formatDate, formatDateTime } from '$lib/format';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();

	const base = $derived(
		resolve('/campaigns/[id]/movimientos/fechas-de-elegibilidad', { id: data.campaign.id })
	);
	const pageHref = (page: number) => `${base}?page=${page}`;
</script>

<svelte:head><title>Cambios de fecha de elegibilidad - {data.campaign.name}</title></svelte:head>

<PageHeader
	title="Cambios de fecha de elegibilidad"
	description="Cada vez que alguien adelantó el día desde el que un cobro en efectivo cuenta para los sorteos: quién, cuándo y por qué."
	breadcrumbs={[
		{ label: data.campaign.name, href: resolve('/campaigns/[id]', { id: data.campaign.id }) },
		{
			label: 'Movimientos recibidos',
			href: resolve('/campaigns/[id]/movimientos', { id: data.campaign.id })
		},
		{ label: 'Cambios de fecha' }
	]}
/>

{#snippet empty()}
	<EmptyState title="No hay cambios de fecha" icon="inbox">
		Si un cobrador registra tarde un cobro en efectivo, la fecha se cambia desde el detalle del
		movimiento y aparece acá.
	</EmptyState>
{/snippet}

<RowList label="Cambios de fecha" empty={data.changes.items.length ? undefined : empty}>
	{#each data.changes.items as change (change.change_id)}
		<Row title="Del {formatDate(change.old_date)} al {formatDate(change.new_date)}">
			{#snippet meta()}
				<span class="flex flex-wrap items-center gap-x-2 text-body-sm text-muted">
					{change.bond_numbers.length === 1 ? 'Bono' : 'Bonos'}
					{#each change.bond_numbers as n (n)}<BondNumber
							number={n}
							digits={change.number_digits}
						/>{/each}
					<span>Lo cobró {change.collector_name}.</span>
				</span>
				<span class="text-body-sm break-words">Motivo: {change.reason}</span>
				<span class="text-body-sm text-muted"
					>{change.actor_name ?? 'Alguien sin nombre'}, el {formatDateTime(change.changed_at)}</span
				>
			{/snippet}
		</Row>
	{/each}
</RowList>

<Pagination
	page={data.changes.page}
	pageCount={Math.max(1, Math.ceil(data.changes.total / data.changes.pageSize))}
	hrefFor={pageHref}
/>
