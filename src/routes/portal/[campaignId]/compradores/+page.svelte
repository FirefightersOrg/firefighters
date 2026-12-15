<script lang="ts">
	import { institutionName } from '$lib/institution';
	import { resolve } from '$app/paths';
	import { EmptyState, PageHeader, Table } from '$lib/components/ui';
	import type { TableColumn } from '$lib/components/ui';
	import Pagination from '$lib/components/ui/Pagination.svelte';
	import { formatMoney } from '$lib/format';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();

	const rows = $derived(data.buyers.map((buyer) => ({ ...buyer })));
	type Row = (typeof rows)[number];
	const columns: TableColumn<Row>[] = [
		{ key: 'displayName', header: 'Comprador', stack: 'primary' },
		{ key: 'balance', header: 'Saldo', align: 'right', stack: 'trailing' },
		{ key: 'phone', header: 'Teléfono', stack: 'secondary' },
		{ key: 'address', header: 'Dirección', stack: 'secondary' },
		{ key: 'saleCount', header: 'Ventas', align: 'right', stack: 'hidden' }
	];
</script>

<svelte:head><title>Mis compradores - {institutionName()}</title></svelte:head>

<PageHeader
	title="Mis compradores"
	description="Compradores de las ventas propias, con los datos necesarios para cobrar."
	breadcrumbs={[{ label: 'Mi portal', href: resolve('/portal') }, { label: 'Mis compradores' }]}
/>

<div class="space-y-6">
	<Table {columns} {rows} caption="Mis compradores" stack>
		{#snippet cell({ row, column })}
			{#if column.key === 'displayName'}
				<a
					class="rounded-sm text-primary-text underline-offset-2 hover:underline"
					href={resolve('/portal/[campaignId]/compradores/[buyerId]', {
						campaignId: data.campaign.id,
						buyerId: row.id
					})}>{row.displayName}</a
				>
			{:else if column.key === 'balance'}
				<span class="tabular-nums">{formatMoney(row.balance, { decimals: 'always' })}</span>
			{:else if column.key === 'phone'}
				{#if row.phone?.trim()}
					<a
						class="inline-flex min-h-touch items-center rounded-sm text-primary-text underline underline-offset-2"
						href="tel:{row.phone.replace(/[^\d+]/g, '')}">{row.phone}</a
					>
				{:else}—{/if}
			{:else if column.key === 'saleCount'}
				<span class="tabular-nums">{row.saleCount}</span>
			{:else}
				{row[column.key as keyof Row] ?? '—'}
			{/if}
		{/snippet}
		{#snippet empty()}
			<EmptyState title={data.collector ? 'Todavía no hay compradores' : 'Sin cobrador vinculado'}>
				{data.collector
					? 'Los compradores aparecen aquí cuando se registra una venta propia.'
					: 'El usuario no está vinculado a un cobrador. Pedir a un administrador que lo vincule.'}
			</EmptyState>
		{/snippet}
	</Table>

	<Pagination
		page={data.pagination.page}
		pageCount={data.pagination.pageCount}
		hrefFor={(target) => {
			const path = resolve('/portal/[campaignId]/compradores', { campaignId: data.campaign.id });
			return target > 1 ? `${path}?page=${target}` : path;
		}}
		label="Páginas de compradores"
	/>
</div>
