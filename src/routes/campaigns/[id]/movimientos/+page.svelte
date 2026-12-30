<script lang="ts">
	import { resolve } from '$app/paths';
	import {
		Alert,
		Badge,
		Button,
		EmptyState,
		Disclosure,
		Field,
		FilterBar,
		Money,
		PageHeader,
		Pagination,
		Row,
		RowList,
		Select,
		StatusBadge,
		TextInput,
		Textarea,
		type AppliedFilter
	} from '$lib/components/ui';
	import { listUrl } from '$lib/list-query';
	import { formatDate, formatDateTime } from '$lib/format';
	import {
		INBOX_FILTERS,
		INBOX_FILTER_LABELS,
		ingestionErrorText,
		MOVEMENT_METHOD_LABELS,
		MOVEMENT_SOURCE_LABELS,
		pendingSaleAlertText,
		unconfirmedMovements,
		type InboxFilter,
		type InboxRow
	} from '$lib/domain/movements';
	import { INBOX_PAGE_SIZE } from '$lib/movements-page';
	import type { PageProps } from './$types';

	let { data, form }: PageProps = $props();

	const base = $derived(resolve('/campaigns/[id]/movimientos', { id: data.campaign.id }));
	/** SAN-254: the tab and the filters live in the query string; every link the inbox draws keeps them. */
	const values = $derived(data.filters);
	const filtered = $derived(Object.values(values).some(Boolean));
	const tabValue = (filter: InboxFilter) => (filter === 'pending' ? '' : filter);
	const filterHref = (filter: InboxFilter) =>
		listUrl(base, { estado: tabValue(filter), ...values });
	const pageHref = (page: number) =>
		listUrl(base, { estado: tabValue(data.filter), ...values }, { page });
	const clearHref = $derived(listUrl(base, { estado: tabValue(data.filter) }));
	const collectorOptions = $derived([
		{ value: '', label: 'Todos' },
		...data.collectors.map((collector) => ({ value: collector.id, label: collector.displayName }))
	]);
	const collectorName = $derived(
		data.collectors.find((collector) => collector.id === values.cobrador)?.displayName ?? null
	);
	/** The folded filters that are applied, as chips; each links to the inbox without it. */
	const applied = $derived<AppliedFilter[]>(
		[
			values.cobrador && {
				key: 'cobrador',
				label: collectorName ? `Cobrador: ${collectorName}` : 'Cobrador'
			},
			values.bono && { key: 'bono', label: `Bono ${values.bono}` }
		]
			.filter((chip) => !!chip)
			.map((chip) => ({
				label: chip.label,
				removeHref: listUrl(
					base,
					{ estado: tabValue(data.filter), ...values },
					{ without: chip.key }
				)
			}))
	);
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
			row.reported_collector_name ? `avisó ${row.reported_collector_name}` : null,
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
		<Button
			href={resolve('/campaigns/[id]/movimientos/fechas-de-elegibilidad', { id: data.campaign.id })}
			>Cambios de fecha</Button
		>
		{#if data.canCreate}
			<Button
				variant="primary"
				href={resolve('/campaigns/[id]/movimientos/nuevo', { id: data.campaign.id })}
				>Cargar transferencia</Button
			>
		{/if}
	{/snippet}
</PageHeader>

{#if data.alerts.beforeCutoff.length || data.alerts.pendingSale.movements}
	<div class="mb-5 flex max-w-[72ch] flex-col gap-3" data-draw-alerts>
		{#if data.alerts.beforeCutoff.length}
			<Alert tone="warning" title="Movimientos con fecha anterior al corte de un sorteo">
				<ul class="m-0 flex list-none flex-col gap-1 p-0">
					{#each data.alerts.beforeCutoff as draw (draw.drawId)}
						<li data-cutoff-alert>
							<a
								class="underline"
								href={resolve('/campaigns/[id]/draws/[drawId]', {
									id: data.campaign.id,
									drawId: draw.drawId
								})}>{draw.name}</a
							>
							(corte {formatDateTime(draw.paymentCutoffAt)}): {unconfirmedMovements(draw.movements)}
							por <Money value={draw.amount} />.
						</li>
					{/each}
				</ul>
				<p class="m-0 mt-2">
					Confirmarlos antes de congelar el padrón para que cuenten en ese sorteo.
				</p>
			</Alert>
		{/if}
		{#if data.alerts.pendingSale.movements}
			<Alert tone="info" title="Movimientos que esperan una venta pendiente">
				<span data-pending-sale-alert>{pendingSaleAlertText(data.alerts.pendingSale)}</span>
				{#if data.alerts.pendingSale.oldestRegisteredAt}
					El más antiguo se registró el {formatDate(data.alerts.pendingSale.oldestRegisteredAt)}.
				{/if}
				{#if data.canConfirmSales}
					<a
						class="underline"
						href={resolve('/campaigns/[id]/sales/pending', { id: data.campaign.id })}
						>Ventas por confirmar</a
					>
				{/if}
			</Alert>
		{/if}
	</div>
{/if}

{#if form?.message}
	<div class="mb-5 max-w-[72ch]">
		<Alert tone={form.success ? 'success' : 'danger'}>{form.message}</Alert>
	</div>
{/if}

{#if data.failedEvents.length}
	<section class="mb-6" aria-labelledby="failed-events-title" data-failed-events>
		<h2 id="failed-events-title" class="m-0 mb-1 text-heading-3">
			Ingresos automáticos que fallaron
		</h2>
		<p class="m-0 mb-3 max-w-[72ch] text-body-sm text-muted">
			Si la fuente vuelve a enviar el ingreso corregido, se procesa solo. Si no se va a arreglar, se
			puede descartar con un motivo. Si hace falta, se puede cargar a mano con
			{#if data.canCreate}<a
					class="underline"
					href={resolve('/campaigns/[id]/movimientos/nuevo', { id: data.campaign.id })}
					>«Cargar transferencia»</a
				>{:else}«Cargar transferencia»{/if}.
		</p>
		{#if data.failedTotal > data.failedEvents.length}
			<p class="m-0 mb-3 text-body-sm" data-failed-cap>
				Se muestran {data.failedEvents.length} de {data.failedTotal} ingresos que fallaron.
			</p>
		{/if}
		<RowList label="Ingresos automáticos que fallaron">
			{#each data.failedEvents as event (event.eventId)}
				<Row
					title={`${MOVEMENT_SOURCE_LABELS[event.source]}, recibido el ${formatDateTime(event.receivedAt)}`}
				>
					{#snippet lead()}
						<span class="inline-block w-[6.5rem] font-figure text-heading-2 tabular-nums sm:w-32">
							{#if event.grossAmount !== null}<Money value={event.grossAmount} />{:else}-{/if}
						</span>
					{/snippet}
					{#snippet meta()}
						<span class="text-body-sm text-muted"
							>{ingestionErrorText(event.error)}{event.operationNumber
								? ` Operación ${event.operationNumber}.`
								: ''}</span
						>
						<div class="mt-1 w-full basis-full">
							<Disclosure summary="Descartar" defaultOpen={form?.eventId === event.eventId}>
								<form method="POST" action="?/dismiss" class="flex flex-col gap-3 pt-2">
									<input type="hidden" name="eventId" value={event.eventId} />
									<input type="hidden" name="requestId" value={event.dismissRequestId} />
									<Field
										label="Motivo"
										required
										hint="Queda en el registro de auditoría. Si la fuente reenvía este ingreso, no se procesa."
									>
										<Textarea name="reason" rows={2} required maxlength={500} />
									</Field>
									<div><Button type="submit">Descartar ingreso</Button></div>
								</form>
							</Disclosure>
						</div>
					{/snippet}
				</Row>
			{/each}
		</RowList>
	</section>
{/if}

<div class="mb-5">
	<FilterBar
		action={base}
		searchName="q"
		searchLabel="Operación, importe o concepto"
		searchValue={values.q}
		{applied}
		clearHref={filtered ? clearHref : undefined}
		open={!!(values.cobrador || values.bono)}
	>
		{#snippet filters()}
			{#if data.filter !== 'pending'}<input type="hidden" name="estado" value={data.filter} />{/if}
			<div class="grid grid-cols-1 gap-4 sm:grid-cols-2">
				<Field
					label="Cobrador"
					id="filter-collector"
					hint="El que avisó, el del bono asignado o el que mandó el aviso desde su celular."
				>
					<Select name="cobrador" value={values.cobrador} options={collectorOptions} />
				</Field>
				<Field label="Número de bono" id="filter-bond">
					<TextInput name="bono" inputmode="numeric" value={values.bono} autocomplete="off" />
				</Field>
			</div>
		{/snippet}
	</FilterBar>
</div>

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
		title={filtered
			? 'Ningún movimiento coincide con la búsqueda'
			: data.filter === 'pending'
				? 'No hay movimientos pendientes'
				: `No hay movimientos en «${INBOX_FILTER_LABELS[data.filter]}»`}
		icon="inbox"
	>
		{#if filtered}
			<!-- eslint-disable-next-line svelte/no-navigation-without-resolve -- base is resolved -->
			<a class="underline" href={clearHref}>Quitar los filtros</a>
		{:else if data.filter === 'pending'}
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
