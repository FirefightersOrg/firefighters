<script lang="ts">
	import { resolve } from '$app/paths';
	import { Button, Disclosure, EmptyState, PageHeader } from '$lib/components/ui';
	import { HELP_GROUP_TITLES, type HelpGroup } from '$lib/domain/help-tasks';
	import { institutionName } from '$lib/institution';
	import type { PageProps } from './$types';

	let { data }: PageProps = $props();
	const current = $derived(data.current);

	const href = (task: string, step = 1) =>
		`${resolve('/ayuda')}?tarea=${task}${step > 1 ? `&paso=${step}` : ''}`;

	const groups = $derived(
		(Object.keys(HELP_GROUP_TITLES) as HelpGroup[])
			.map((id) => ({
				id,
				title: HELP_GROUP_TITLES[id],
				tasks: data.tasks.filter((task) => task.group === id)
			}))
			.filter((group) => group.tasks.length > 0)
	);
	const siblings = $derived(data.tasks.filter((task) => task.group === current?.group));

	const previous = $derived(current ? siblings[data.index - 1] : undefined);
	const next = $derived(current ? siblings[data.index + 1] : undefined);

	// The steps are the chapters of the video: the marked one follows the playback, and choosing one
	// plays from there. It starts at the step in the URL.
	let step = $derived(data.current?.step ?? 1);
	let video = $state<HTMLVideoElement>();

	function follow() {
		if (!video || !current) return;
		const time = video.currentTime + 0.05;
		step = Math.max(current.times.filter((start) => start <= time).length, 1);
	}

	function play(event: MouseEvent, index: number) {
		if (!video || !current) return;
		if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
		event.preventDefault();
		const player = video;
		const start = current.times[index];
		step = index + 1;
		player.currentTime = start;
		// With preload="none" the position may be lost until the file's metadata arrives.
		if (player.readyState === 0)
			player.addEventListener('loadedmetadata', () => (player.currentTime = start), { once: true });
		void player.play().catch(() => {});
	}
</script>

<svelte:head><title>Ayuda - {institutionName()}</title></svelte:head>

<PageHeader title="Ayuda" description="Elegir una tarea y seguir los pasos." />

<!-- eslint-disable svelte/no-navigation-without-resolve -- every href is built on resolve('/ayuda') -->
{#snippet taskList()}
	{#each groups as group (group.id)}
		{#if groups.length > 1}
			<p class="m-0 mt-4 mb-1 px-3 text-body-sm text-subtle first:mt-0">{group.title}</p>
		{/if}
		<ol class="m-0 list-none p-0" aria-label={group.title}>
			{#each group.tasks as task, i (task.id)}
				<li>
					<a
						href={href(task.id)}
						aria-current={task.id === current?.id ? 'page' : undefined}
						class="flex min-h-control-md items-center gap-2 rounded-r-md border-l-[3px] border-transparent px-3 py-1 text-label text-muted hover:bg-surface-hover hover:text-text focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-focus aria-[current=page]:border-accent aria-[current=page]:bg-surface aria-[current=page]:font-semibold aria-[current=page]:text-text pointer-coarse:min-h-touch"
						><span class="w-6 shrink-0 text-right tabular-nums">{i + 1}.</span>{task.title}</a
					>
				</li>
			{/each}
		</ol>
	{/each}
{/snippet}

{#if !current}
	<EmptyState title="Todavía no hay tareas de ayuda para este usuario" />
{:else}
	<div class="grid gap-6 lg:grid-cols-[260px_minmax(0,1fr)] lg:gap-10">
		<nav aria-label="Tareas" class="hidden lg:block">{@render taskList()}</nav>

		<nav aria-label="Elegir tarea" class="lg:hidden">
			<!-- Keyed: choosing a task closes the list. -->
			{#key current.id}
				<Disclosure summary="Tarea {data.index + 1} de {siblings.length}">
					{@render taskList()}
				</Disclosure>
			{/key}
		</nav>

		<section aria-labelledby="task-title" class="flex min-w-0 max-w-[720px] flex-col gap-5">
			<h2 id="task-title" class="m-0 text-heading-2 text-text">{current.title}</h2>
			{#if current.video}
				<p class="m-0 text-body-sm text-muted">Tocar un paso para verlo en el video.</p>
			{/if}

			{#key current.id}
				{#if current.video}
					<!-- No captions: the video is silent and the steps below are its text. -->
					<!-- Stays in view, so the steps can be read along with it. -->
					<video
						bind:this={video}
						ontimeupdate={follow}
						controls
						preload="none"
						playsinline
						muted
						poster={current.poster}
						src={current.video}
						aria-label="Video: {current.title}"
						class={[
							'sticky top-14 z-10 rounded-lg border border-border bg-surface-sunken',
							current.group === 'collector'
								? 'mx-auto aspect-[390/844] h-[45vh] max-w-full'
								: 'aspect-video w-full'
						]}
					></video>
				{:else}
					<p
						class="m-0 rounded-lg border border-dashed border-border-strong px-4 py-6 text-center text-body text-muted"
					>
						Video próximamente
					</p>
				{/if}
			{/key}

			<ol class="m-0 flex list-none flex-col gap-2 p-0" aria-label="Pasos">
				{#each current.steps as text, i (i)}
					{@const box =
						'flex min-h-touch items-center gap-3 rounded-md border border-border px-4 py-3 text-body'}
					<li>
						{#if current.video}
							<a
								href={href(current.id, i + 1)}
								data-sveltekit-noscroll
								data-sveltekit-keepfocus
								onclick={(event) => play(event, i)}
								aria-current={i + 1 === step ? 'step' : undefined}
								class="{box} text-muted hover:bg-surface-hover focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-focus aria-[current=step]:border-accent aria-[current=step]:bg-surface aria-[current=step]:font-semibold aria-[current=step]:text-text"
								><span class="w-6 shrink-0 text-right tabular-nums">{i + 1}.</span>{text}</a
							>
						{:else}
							<p class="{box} m-0 text-text">
								<span class="w-6 shrink-0 text-right tabular-nums">{i + 1}.</span>{text}
							</p>
						{/if}
					</li>
				{/each}
			</ol>

			<div class="flex flex-wrap items-center justify-between gap-3">
				<div>
					{#if previous}
						<Button href={href(previous.id)}>Tarea anterior</Button>
					{/if}
				</div>
				<div>
					{#if next}
						<Button href={href(next.id)} variant="primary">Siguiente tarea</Button>
					{/if}
				</div>
			</div>
		</section>
	</div>
{/if}
