<script lang="ts">
	import { resolve } from '$app/paths';
	import {
		Button,
		Field,
		Textarea,
		Alert,
		PageHeader,
		EmptyState,
		Pagination,
		Badge
	} from '$lib/components/ui';
	import { formatDateTime, formatMoney } from '$lib/format';
	import { PAYMENT_MODE_LABELS } from '$lib/domain/sales';
	import type { PageProps } from './$types';
	let { data, form }: PageProps = $props();
	const name = (b: (typeof data.sales)[number]['buyers']) =>
		b?.business_name || [b?.first_name, b?.last_name].filter(Boolean).join(' ');
	const pageHref = (page: number) =>
		`${resolve('/campaigns/[id]/sales/pending', { id: data.campaign.id })}?page=${page}`;
</script>

<svelte:head><title>Ventas por confirmar - {data.campaign.name}</title></svelte:head>
<PageHeader
	title="Ventas por confirmar"
	description={`${data.total} pendientes en ${data.campaign.name}`}
	breadcrumbs={[
		{ label: data.campaign.name, href: resolve('/campaigns/[id]', { id: data.campaign.id }) },
		{ label: 'Ventas por confirmar' }
	]}
/>
{#if form?.message}<Alert tone={'success' in form ? 'success' : 'danger'}>{form.message}</Alert
	>{/if}
<p class="text-body-sm text-muted">
	Confirmar después de verificar la venta. Si hay un cobro inicial, incluirlo en la rendición
	también confirma la venta. Los cobros se confirman al cerrar la rendición.
</p>
{#if !data.sales.length}<EmptyState title="No hay ventas por confirmar" />{/if}
<div class="flex flex-col divide-y divide-border">
	{#each data.sales as sale (sale.id)}
		<section
			class="grid min-w-0 gap-5 py-6 lg:grid-cols-2"
			aria-label={`Venta de ${name(sale.buyers)}`}
		>
			<div class="min-w-0 break-words">
				<h2 class="text-heading-sm">
					Bono {(sale.bonds?.bond_numbers ?? [])
						.filter((n) => n.number_kind === 'base')
						.map((n) => n.number_value)
						.join(', ')}
				</h2>
				<p>{name(sale.buyers)}{sale.buyers?.phone ? ` (${sale.buyers.phone})` : ''}</p>
				{#if sale.buyers?.created_by_collector}<Badge tone="info"
						>Comprador creado por un cobrador</Badge
					>{/if}
				<p class="text-body-sm">Cobrador: {sale.collectors?.display_name ?? '—'}</p>
				<p class="text-body-sm">
					{formatDateTime(sale.sold_at)}. {PAYMENT_MODE_LABELS[sale.payment_mode]}. {formatMoney(
						sale.total_amount
					)}
				</p>
			</div>
			<div class="flex min-w-0 flex-col gap-4">
				<form method="POST" action="?/confirm">
					<input type="hidden" name="saleId" value={sale.id} /><Button
						type="submit"
						variant="primary">Confirmar venta</Button
					>
				</form>
				<form method="POST" action="?/reject" class="flex min-w-0 flex-col gap-3">
					<input type="hidden" name="saleId" value={sale.id} />
					<Field label="Motivo del rechazo" required hint="Hasta 1000 caracteres."
						><Textarea name="reason" rows={2} /></Field
					>
					<div><Button type="submit" variant="danger">Rechazar venta</Button></div>
				</form>
			</div>
		</section>
	{/each}
</div>
<Pagination
	page={data.page}
	pageCount={Math.max(1, Math.ceil(data.total / 25))}
	hrefFor={pageHref}
/>
