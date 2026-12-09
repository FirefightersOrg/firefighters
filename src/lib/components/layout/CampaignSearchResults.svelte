<script lang="ts">
	import { resolve } from '$app/paths';
	import { Row, RowList } from '$lib/components/ui';
	import { SEARCH_KINDS, type CampaignSearchResult } from '$lib/domain/campaign-search';
	let {
		campaignId,
		results,
		status = 'ready'
	}: {
		campaignId: string;
		results: CampaignSearchResult[];
		status?: 'idle' | 'loading' | 'ready' | 'error';
	} = $props();
	const href = (row: CampaignSearchResult) => {
		if (row.kind === 'buyer')
			return resolve('/campaigns/[id]/buyers/[buyerId]', { id: campaignId, buyerId: row.id });
		if (row.kind === 'collector')
			return resolve('/campaigns/[id]/collectors/[collectorId]', {
				id: campaignId,
				collectorId: row.id
			});
		return resolve('/campaigns/[id]/bonds/[bondId]', { id: campaignId, bondId: row.id });
	};
</script>

<!-- Visual only: CampaignSearch announces the state from a live region outside the hidden popup. -->
<p class="my-2 text-body-sm text-muted">
	{#if status === 'loading'}Buscando…{:else if status === 'error'}No se pudo realizar la búsqueda.
		Volver a intentar.{:else if results.length === 0}No hay resultados en esta campaña.{:else}Hasta
		10 resultados por grupo.{/if}
</p>
{#each SEARCH_KINDS as group (group.kind)}
	{@const rows = results.filter((row) => row.kind === group.kind)}
	{#if rows.length}
		<p class="m-0 border-b border-border pt-3 pb-1 text-label font-semibold text-muted">
			{group.label}
		</p>
		<RowList label={group.label}>
			{#each rows as row (row.id)}<Row
					title={row.label}
					detail={row.detail ?? undefined}
					href={href(row)}
				/>{/each}
		</RowList>
	{/if}
{/each}
