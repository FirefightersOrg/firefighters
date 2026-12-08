<script lang="ts">
	import '../app.css';
	import { onMount } from 'svelte';
	import { clearChoices } from '$lib/client/remember-choices';
	import UpdatePrompt from '$lib/pwa/UpdatePrompt.svelte';
	import favicon from '$lib/assets/favicon.svg';

	let { children, data } = $props();
	onMount(() => {
		const clearOnLogout = (event: SubmitEvent) => {
			const form = event.target;
			if (form instanceof HTMLFormElement && new URL(form.action).pathname === '/logout')
				clearChoices(data.user?.id ?? '');
		};
		document.addEventListener('submit', clearOnLogout, true);
		return () => document.removeEventListener('submit', clearOnLogout, true);
	});
	// Signed out without the logout form (expired session, another tab): forget every user's choices.
	$effect(() => {
		if (!data.user) clearChoices(null);
	});
</script>

<svelte:head>
	<link rel="icon" href={favicon} />
</svelte:head>

{@render children()}

<UpdatePrompt />
