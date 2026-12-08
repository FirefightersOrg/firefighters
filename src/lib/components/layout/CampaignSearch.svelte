<script lang="ts">
	import { tick } from 'svelte';
	import { resolve } from '$app/paths';
	import { afterNavigate, goto } from '$app/navigation';
	import { Button, TextInput } from '$lib/components/ui';
	import {
		searchFocusIndex,
		searchStatusMessage,
		type CampaignSearchResult
	} from '$lib/domain/campaign-search';
	import CampaignSearchResults from './CampaignSearchResults.svelte';

	let {
		campaignId,
		canViewBonds,
		wide = false
	}: { campaignId: string; canViewBonds: boolean; wide?: boolean } = $props();
	const uid = $props.id();
	let root: HTMLDivElement;
	let query = $state('');
	let results = $state<CampaignSearchResult[]>([]);
	let searchState = $state<'idle' | 'loading' | 'ready' | 'error'>('idle');
	let dismissed = $state(false);
	let version = 0;
	let pending: AbortController | undefined;
	let debounceTimer: ReturnType<typeof setTimeout> | undefined;
	const visible = $derived(!dismissed && searchState !== 'idle');
	// Announced from outside the popup: a live region inside a `hidden` container is never read.
	const announcement = $derived(visible ? searchStatusMessage(searchState, results.length) : '');

	function close() {
		dismissed = true;
		version++;
		pending?.abort();
	}
	afterNavigate(() => {
		close();
		query = '';
		searchState = 'idle';
	});

	async function search(value: string) {
		pending?.abort();
		const controller = new AbortController();
		pending = controller;
		const current = ++version;
		searchState = 'loading';
		results = [];
		try {
			const endpoint = resolve('/api/campaigns/[id]/search', { id: campaignId });
			const response = await fetch(`${endpoint}?${new URLSearchParams({ q: value })}`, {
				signal: controller.signal
			});
			if (!response.ok) throw new Error('search failed');
			const rows: CampaignSearchResult[] = await response.json();
			if (current !== version) return;
			results = rows;
			searchState = 'ready';
			return rows;
		} catch {
			if (current === version && !controller.signal.aborted) searchState = 'error';
		}
	}
	$effect(() => {
		const value = query.trim();
		const hidden = dismissed;
		version++;
		pending?.abort();
		results = [];
		if (!value || hidden) {
			searchState = 'idle';
			return;
		}
		searchState = 'loading';
		debounceTimer = setTimeout(() => void search(value), 250);
		return () => {
			clearTimeout(debounceTimer);
			pending?.abort();
		};
	});
	function keydown(event: KeyboardEvent) {
		if (event.key === 'Escape') {
			event.preventDefault();
			event.stopPropagation();
			close();
			root.querySelector('input')?.focus();
			return;
		}
		if (!visible || !['ArrowDown', 'ArrowUp'].includes(event.key)) return;
		event.preventDefault();
		const links = [...root.querySelectorAll<HTMLAnchorElement>('[data-search-results] a')];
		const index = links.findIndex((link) => link === document.activeElement);
		const next = searchFocusIndex(index, links.length, event.key);
		if (next < 0) root.querySelector('input')?.focus();
		else links[next].focus();
	}
</script>

<!-- The search is a native form and results are real links: Tab and Enter work normally. -->
<!-- svelte-ignore a11y_no_static_element_interactions -->
<div
	bind:this={root}
	class="relative min-w-0"
	onkeydown={keydown}
	onfocusout={(event) => {
		if (!root.contains(event.relatedTarget as Node)) close();
	}}
>
	<form
		method="GET"
		action={resolve('/campaigns/[id]/bonds', { id: campaignId })}
		role="search"
		aria-label="Buscar en la campaña"
		class="flex min-w-0 gap-2"
		onsubmit={async (event) => {
			event.preventDefault();
			const value = query.trim();
			if (!value) return;
			dismissed = false;
			await tick();
			clearTimeout(debounceTimer);
			const rows = await search(value);
			// Preserve number-only navigation, while a digits-only phone can still find buyers.
			if (
				canViewBonds &&
				/^\d+$/.test(value) &&
				rows &&
				(rows.some((row) => row.kind === 'bond') || rows.length === 0)
			) {
				await goto(
					// eslint-disable-next-line svelte/no-navigation-without-resolve -- route is resolved before adding the query string
					`${resolve('/campaigns/[id]/bonds', { id: campaignId })}?${new URLSearchParams({ base: value })}`
				);
			}
		}}
	>
		<div class={wide ? 'min-w-0 flex-1' : 'w-64'}>
			<label for={uid} class="sr-only">Número, nombre o teléfono</label>
			<TextInput
				id={uid}
				name="base"
				bind:value={query}
				autocomplete="off"
				placeholder="Número, nombre o teléfono"
				class="min-h-touch"
				role="combobox"
				aria-haspopup="dialog"
				aria-autocomplete="list"
				aria-controls={`${uid}-results`}
				aria-expanded={visible}
				aria-describedby={`${uid}-help`}
				oninput={() => {
					dismissed = false;
				}}
			/>
		</div>
		<Button type="submit" icon="search" aria-label="Buscar" class="min-h-touch min-w-touch" />
	</form>
	<span id="{uid}-help" class="sr-only"
		>Buscar en esta campaña. Enter busca; las flechas recorren los resultados, Enter abre el
		resultado elegido y Escape cierra.</span
	>
	<p role="status" class="sr-only" data-search-status>{announcement}</p>
	<div
		id="{uid}-results"
		hidden={!visible}
		data-search-results
		role="dialog"
		aria-label="Resultados de búsqueda"
		class="absolute inset-x-0 top-full z-10 mt-2 max-h-[60vh] overflow-y-auto rounded-md border border-border bg-surface px-3 pb-2 shadow-lg"
	>
		<CampaignSearchResults {campaignId} {results} status={searchState} />
	</div>
</div>
