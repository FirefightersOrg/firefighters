<script lang="ts">
	import { institutionName } from '$lib/institution';
	import { resolve } from '$app/paths';
	import { PageHeader } from '$lib/components/ui';
	import ReportView from '$lib/components/reports/ReportView.svelte';
	import { movementModel } from '$lib/components/reports/movement-models';
	import { MOVEMENT_VIEW_EXPORT_KEYS } from '$lib/domain/movement-report-exports';
	import { MOVEMENT_REPORT_VIEWS } from '$lib/report-views';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();
	const campaign = $derived(data.campaign);
	const base = $derived(resolve('/campaigns/[id]/reports/movimientos', { id: campaign.id }));
	const view = $derived(data.view ?? 'aging');
	const model = $derived(movementModel(data, view));
</script>

<svelte:head
	><title>Reportes de movimientos - {campaign.name} - {institutionName()}</title></svelte:head
>
<PageHeader
	title="Reportes de movimientos"
	description="Dinero recibido: antigüedad, efectivo en poder de cobradores, rendiciones y conciliación. Sin datos de quien pagó. Fechas de Buenos Aires."
	breadcrumbs={[
		{ label: 'Reportes operativos', href: resolve('/campaigns/[id]/reports', { id: campaign.id }) },
		{ label: 'Reportes de movimientos' }
	]}
/>
<div class="min-w-0 space-y-4">
	<ReportView
		campaignId={campaign.id}
		{base}
		params={{}}
		views={MOVEMENT_REPORT_VIEWS}
		{view}
		page={data.page ?? 1}
		title={model.title}
		fields={model.fields}
		rows={model.rows}
		totals={model.totals}
		empty={model.empty}
		report={MOVEMENT_VIEW_EXPORT_KEYS[view]}
		canExport={data.canExport}
	/>
	{#if model.note}<p class="text-body-sm text-muted">{model.note}</p>{/if}
</div>
