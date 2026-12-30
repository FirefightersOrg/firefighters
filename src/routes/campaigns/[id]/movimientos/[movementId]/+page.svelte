<script lang="ts">
	import { resolve } from '$app/paths';
	import { page } from '$app/state';
	import {
		Alert,
		Badge,
		Button,
		Disclosure,
		Field,
		Money,
		MoneySheet,
		PageHeader,
		RadioGroup,
		Row,
		RowList,
		Select,
		StatusBadge,
		Textarea,
		TextInput
	} from '$lib/components/ui';
	import { formatDate, formatDateTime, formatIdentification, formatMoney } from '$lib/format';
	import {
		ALLOCATION_KIND_LABELS,
		ALLOCATION_METHOD_LABELS,
		MOVEMENT_METHOD_LABELS,
		MOVEMENT_SOURCE_LABELS,
		MOVEMENT_VERIFICATION_LABELS,
		canConfirm,
		GENERIC_REVIEW_REASON,
		isPending,
		proposedAllocations,
		type MovementAllocation
	} from '$lib/domain/movements';
	import type { PageProps } from './$types';

	let { data, form }: PageProps = $props();

	const m = $derived(data.detail.movement);
	const allocations = $derived(data.detail.allocations);
	const live = $derived(
		allocations.filter((a) => a.status === 'proposed' || a.status === 'applied')
	);
	const released = $derived(allocations.filter((a) => a.status === 'released'));
	const suggested = $derived(allocations.filter((a) => a.status === 'suggested'));
	const sum = (rows: MovementAllocation[]) => rows.reduce((total, a) => total + a.amount, 0);
	const applied = $derived(
		sum(live.filter((a) => a.kind === 'installment' && a.status === 'applied'))
	);
	const proposed = $derived(sum(proposedAllocations(data.detail)));
	const disposed = $derived(sum(live.filter((a) => a.kind !== 'installment')));
	const pending = $derived(isPending(m.status));
	const confirmable = $derived(data.can.confirm && canConfirm(data.detail));
	const identifiable = $derived(data.can.identify && pending && m.remainder > 0 && !m.needs_review);
	const conflicts = $derived(data.detail.claims.filter((c) => c.status === 'conflict'));
	// A matched or conflicting claim keeps the movement in its campaign until it is resolved (SAN-221).
	const claimsOpen = $derived(
		data.detail.claims.some((c) => c.status === 'matched' || c.status === 'conflict')
	);
	/** Proposals this person may release: a return or «no corresponde» also needs movement.reject. */
	const releasable = $derived(
		data.can.identify
			? live.filter((a) => a.status === 'proposed' && (a.kind === 'installment' || data.can.reject))
			: []
	);
	/** A collector's cash declaration not yet confirmed is rejected whole, even when fully assigned. */
	const cashDeclaration = $derived(m.source === 'collector_cash' && applied === 0);
	const disposable = $derived(
		data.can.reject && pending && !m.needs_review && (m.remainder > 0 || cashDeclaration)
	);
	const base = $derived(
		resolve('/campaigns/[id]/movimientos/[movementId]', {
			id: data.campaign.id,
			movementId: m.id
		})
	);
	const paidOn = $derived(
		m.paid_at_precision === 'date_only' ? formatDate(m.paid_at) : `${formatDateTime(m.paid_at)}`
	);
	const bonds = (numbers: number[]) =>
		numbers.length
			? `${numbers.length === 1 ? 'Bono' : 'Bonos'} ${numbers.join(', ')}`
			: 'Sin bono';
	const allocationTitle = (a: MovementAllocation) =>
		a.kind === 'installment'
			? `${bonds(a.bond_numbers)}, cuota ${a.installment_number}`
			: ALLOCATION_KIND_LABELS[a.kind];
	const allocationDetail = (a: MovementAllocation) => {
		if (a.kind !== 'installment')
			return [a.reason, a.refund_reference ? `referencia ${a.refund_reference}` : null]
				.filter(Boolean)
				.join('. ');
		const who = [a.buyer_name, a.collector_name ? `cobrador ${a.collector_name}` : null]
			.filter(Boolean)
			.join(', ');
		return [who, ALLOCATION_METHOD_LABELS[a.method]].filter(Boolean).join('. ');
	};
	/** The day the payments will count for the draw: cash counts from the later of declared and registered (4.4.1). */
	const countsFrom = $derived(
		m.method === 'cash' && m.registered_at > m.paid_at ? m.registered_at : m.paid_at
	);
	/** Default amounts: the remainder fills the oldest open installments first. */
	const cents = (value: number) => Math.round(value * 100);
	/** Cents as typed in Argentina: `1000`, or `1000,50` with decimals. */
	const typed = (value: number) =>
		value % 100
			? `${Math.trunc(value / 100)},${String(value % 100).padStart(2, '0')}`
			: String(value / 100);
	const defaults = (installments: { id: string; open: number }[]) => {
		let left = cents(m.remainder);
		return Object.fromEntries(
			installments.map((i) => {
				const amount = Math.max(0, Math.min(cents(i.open), left));
				left -= amount;
				return [i.id, amount ? typed(amount) : ''];
			})
		);
	};
	const failed = (action: string) => form && !form.success && form.action === action;
</script>

<svelte:head
	><title>Movimiento de {formatMoney(m.gross_amount)} - {data.campaign.name}</title></svelte:head
>

{#snippet noAllocations()}
	<p class="py-3 text-body-sm text-muted">Todavía no está asignado a ninguna cuota.</p>
{/snippet}

<PageHeader
	title={`${MOVEMENT_METHOD_LABELS[m.method]} de ${formatMoney(m.gross_amount)}`}
	description={`Pagado el ${paidOn}. ${m.source === 'collector_cash' && m.collector_name ? `Efectivo de ${m.collector_name}.` : `${MOVEMENT_SOURCE_LABELS[m.source]}.`}`}
	breadcrumbs={[
		{ label: data.campaign.name, href: resolve('/campaigns/[id]', { id: data.campaign.id }) },
		{
			label: 'Movimientos recibidos',
			href: resolve('/campaigns/[id]/movimientos', { id: data.campaign.id })
		},
		{ label: 'Movimiento' }
	]}
/>

<!-- One message per action, at the top where the page lands after posting. Alert carries its own
     role (alert for errors, status otherwise): no live region around it. -->
{#if form?.message}
	<div class="mb-5">
		<Alert tone={form.success ? 'success' : 'danger'}>{form.message}</Alert>
	</div>
{:else if page.url.searchParams.has('existente')}
	<div class="mb-5">
		<Alert tone="info"
			>Ya había un movimiento con ese número de operación en esa cuenta. No se cargó otro: este es
			el que existe.</Alert
		>
	</div>
{:else if page.url.searchParams.has('cargado')}
	<div class="mb-5">
		<Alert tone="success"
			>{live.length
				? 'Transferencia cargada. El sistema la asignó con una regla: revisarla y confirmarla.'
				: 'Transferencia cargada. Ahora identificar a qué bono corresponde.'}</Alert
		>
	</div>
{/if}

<div class="grid gap-8 lg:grid-cols-[minmax(0,1fr)_minmax(320px,380px)]">
	<div class="flex min-w-0 flex-col gap-8">
		<div class="flex flex-wrap items-center gap-2">
			<StatusBadge kind="movement" status={m.status} />
			{#if m.needs_review}<Badge tone="danger">A revisar</Badge>{/if}
			{#if m.custody === 'collector'}<Badge tone="warning">En poder del cobrador</Badge>{/if}
		</div>

		{#if m.needs_review}
			<Alert tone="warning" title="Este movimiento está en revisión">
				{m.review_reason ?? GENERIC_REVIEW_REASON} No se puede confirmar hasta que alguien lo revise.
				{#if data.can.identify && !conflicts.length}
					<form method="POST" action="?/review" class="mt-3 flex flex-col gap-3">
						<input type="hidden" name="_action" value="review" />
						<Field label="Qué se revisó" required hint="Queda en el registro de auditoría.">
							<Textarea name="reason" rows={2} required maxlength={1000} />
						</Field>
						<div><Button type="submit">Quitar la revisión</Button></div>
					</form>
				{/if}
			</Alert>
		{/if}

		<section aria-labelledby="datos" class="flex flex-col gap-3">
			<h2 id="datos" class="m-0 border-b border-border-strong pb-2 text-heading-3 text-text">
				Datos del movimiento
			</h2>
			<dl class="grid gap-x-6 gap-y-3 sm:grid-cols-2">
				<div>
					<dt class="text-body-sm text-muted">Pagado el</dt>
					<dd>{paidOn}{m.paid_at_precision === 'date_only' ? ' (sin hora)' : ''}</dd>
				</div>
				<div>
					<dt class="text-body-sm text-muted">Registrado el</dt>
					<dd>{formatDateTime(m.registered_at)}</dd>
				</div>
				<div>
					<dt class="text-body-sm text-muted">Origen</dt>
					<dd>{MOVEMENT_SOURCE_LABELS[m.source]}</dd>
				</div>
				<div>
					<dt class="text-body-sm text-muted">Verificación</dt>
					<dd>{MOVEMENT_VERIFICATION_LABELS[m.verification]}</dd>
				</div>
				{#if m.operation_number}
					<div>
						<dt class="text-body-sm text-muted">Número de operación</dt>
						<dd class="font-mono">{m.operation_number}</dd>
					</div>
				{/if}
				{#if m.receiving_account}
					<div>
						<dt class="text-body-sm text-muted">Cuenta que recibió</dt>
						<dd>{m.receiving_account}</dd>
					</div>
				{/if}
				{#if m.concept}
					<div class="sm:col-span-2">
						<dt class="text-body-sm text-muted">Concepto</dt>
						<dd class="break-words">{m.concept}</dd>
					</div>
				{/if}
				{#if m.collector_name && m.source === 'collector_cash'}
					<div>
						<dt class="text-body-sm text-muted">Cobrador</dt>
						<dd>{m.collector_name}</dd>
					</div>
				{/if}
				{#if m.reported_collector_name}
					<div data-reported-collector>
						<dt class="text-body-sm text-muted">Cobrador que avisó</dt>
						<dd>{m.reported_collector_name}</dd>
					</div>
				{/if}
				{#if m.collector_note}
					<div class="sm:col-span-2">
						<dt class="text-body-sm text-muted">Nota del cobrador</dt>
						<dd class="break-words">{m.collector_note}</dd>
					</div>
				{/if}
			</dl>
			{#if data.can.reportCollector && data.collectors.length}
				<Disclosure
					summary={m.reported_collector_name
						? 'Cambiar el cobrador que avisó'
						: 'Anotar qué cobrador avisó'}
					defaultOpen={form?.action === 'reported' && !form?.success}
				>
					<form method="POST" action="?/reported" class="flex flex-col gap-3 pt-2">
						<input type="hidden" name="_action" value="reported" />
						<Field
							label="Cobrador que avisó"
							hint="Sirve para buscarlo en la bandeja por ese cobrador. No asigna la plata a ningún bono."
						>
							<Select
								name="collectorId"
								value={m.reported_collector_id ?? ''}
								options={[
									{ value: '', label: 'Ninguno' },
									...data.collectors.map((collector) => ({
										value: collector.id,
										label: collector.displayName
									})),
									// A collector deactivated since keeps showing, so saving does not clear it.
									...(m.reported_collector_id &&
									!data.collectors.some((collector) => collector.id === m.reported_collector_id)
										? [
												{
													value: m.reported_collector_id,
													label: m.reported_collector_name ?? 'Cobrador dado de baja'
												}
											]
										: [])
								]}
							/>
						</Field>
						<div><Button type="submit">Guardar</Button></div>
					</form>
				</Disclosure>
			{/if}
		</section>

		{#if data.eligibility}
			{@const reportHref = resolve('/campaigns/[id]/movimientos/fechas-de-elegibilidad', {
				id: data.campaign.id
			})}
			<section aria-labelledby="sorteos" class="flex flex-col gap-3" data-eligibility>
				<h2 id="sorteos" class="m-0 border-b border-border-strong pb-2 text-heading-3 text-text">
					Fecha para los sorteos
				</h2>
				{#each data.eligibility.payments ?? [] as p (p.paymentId)}
					{@const counts = p.countsFromDate ?? p.paymentDate}
					{@const closed = p.settlementStatus === 'closed' || p.settlementStatus === 'corrected'}
					<dl class="grid gap-x-6 gap-y-3 sm:grid-cols-3">
						<div>
							<dt class="text-body-sm text-muted">Cuenta desde</dt>
							<dd class="flex flex-wrap items-center gap-2">
								{formatDate(counts)}
								{#if p.overridden}<Badge tone="info">Fecha cambiada</Badge>{/if}
							</dd>
						</div>
						<div>
							<dt class="text-body-sm text-muted">Día declarado</dt>
							<dd>{formatDate(p.paymentDate)}</dd>
						</div>
						<div>
							<dt class="text-body-sm text-muted">Día en que se registró</dt>
							<dd>{formatDate(data.eligibility.registeredDay)}</dd>
						</div>
					</dl>
					{#if counts > p.paymentDate}
						<p class="m-0 max-w-[60ch] text-body-sm text-muted">
							El efectivo cuenta para los sorteos desde el día en que el cobrador lo registró, no
							desde el día que declaró.
						</p>
						{#if data.can.overrideEligibility && (!closed || data.can.overrideClosed)}
							<Disclosure
								summary="Cambiar la fecha para los sorteos"
								defaultOpen={!!failed('eligibility')}
							>
								<form method="POST" action="?/eligibility" class="flex flex-col gap-3">
									<input type="hidden" name="_action" value="eligibility" />
									<input type="hidden" name="paymentId" value={p.paymentId} />
									<p class="m-0 max-w-[60ch] text-body-sm">
										Solo para un cobro que el cobrador recibió antes y registró tarde. Si un sorteo
										afectado ya tiene el padrón congelado, la fecha no se puede cambiar.
									</p>
									<Field
										label="Nueva fecha"
										required
										hint="Entre el {formatDate(p.paymentDate)} y el {formatDate(
											data.eligibility.registeredDay
										)}."
									>
										<TextInput
											name="newDate"
											type="date"
											required
											min={p.paymentDate}
											max={data.eligibility.registeredDay}
										/>
									</Field>
									<Field
										label="Motivo"
										required
										hint="Queda en el informe de cambios de fecha y en la auditoría."
									>
										<Textarea name="reason" rows={2} required maxlength={1000} />
									</Field>
									<div><Button type="submit">Cambiar la fecha</Button></div>
								</form>
							</Disclosure>
						{:else if data.can.overrideEligibility && closed}
							<p class="m-0 max-w-[60ch] text-body-sm text-muted">
								Con la rendición cerrada, solo un administrador puede cambiar esta fecha.
							</p>
						{/if}
					{/if}
				{/each}
				<p class="m-0 text-body-sm">
					<a class="underline" href={reportHref}>Informe de cambios de fecha</a>
				</p>
			</section>
		{/if}

		{#if data.detail.payer_visible && m.source !== 'collector_cash'}
			<section aria-labelledby="paga" class="flex flex-col gap-3">
				<h2 id="paga" class="m-0 border-b border-border-strong pb-2 text-heading-3 text-text">
					Quién pagó
				</h2>
				{#if data.detail.payer}
					<dl class="grid gap-x-6 gap-y-3 sm:grid-cols-2">
						<div>
							<dt class="text-body-sm text-muted">Titular</dt>
							<dd>{data.detail.payer.holder_name ?? 'Sin nombre'}</dd>
						</div>
						{#if data.detail.payer.tax_id}
							<div>
								<dt class="text-body-sm text-muted">CUIL o CUIT</dt>
								<dd>{formatIdentification(data.detail.payer.tax_id)}</dd>
							</div>
						{/if}
						{#if data.detail.payer.cbu || data.detail.payer.alias}
							<div class="sm:col-span-2">
								<dt class="text-body-sm text-muted">Cuenta</dt>
								<dd class="break-all">
									{[data.detail.payer.cbu, data.detail.payer.alias].filter(Boolean).join(', ')}
								</dd>
							</div>
						{/if}
					</dl>
				{:else}
					<p class="text-body-sm text-muted">El origen no informó quién pagó.</p>
				{/if}
			</section>
		{/if}

		<section aria-labelledby="asignaciones" class="flex flex-col gap-3">
			<h2 id="asignaciones" class="m-0 border-b border-border-strong pb-2 text-heading-3 text-text">
				A qué se aplica
			</h2>
			<RowList label="Asignaciones del movimiento" empty={live.length ? undefined : noAllocations}>
				{#each live as a (a.id)}
					<Row
						title={allocationTitle(a)}
						detail={allocationDetail(a)}
						href={a.sale_id
							? resolve('/campaigns/[id]/sales/[saleId]', {
									id: data.campaign.id,
									saleId: a.sale_id
								})
							: undefined}
					>
						{#snippet trailing()}
							<span class="flex flex-col items-end gap-1">
								<Money value={a.amount} />
								<StatusBadge kind="allocation" status={a.status} />
							</span>
						{/snippet}
					</Row>
				{/each}
			</RowList>
			{#if releasable.length}
				<Disclosure
					summary={releasable.length === 1 ? 'Liberar la asignación' : 'Liberar una asignación'}
					defaultOpen={!!failed('release')}
				>
					<form method="POST" action="?/release" class="flex flex-col gap-3">
						<input type="hidden" name="_action" value="release" />
						{#if releasable.length === 1}
							<input type="hidden" name="allocationId" value={releasable[0].id} />
							<p class="text-body-sm">
								{allocationTitle(releasable[0])} por {formatMoney(releasable[0].amount)}. Ese
								importe vuelve a estar sin asignar.
							</p>
						{:else}
							<RadioGroup
								legend="Asignación a liberar"
								name="allocationId"
								required
								options={releasable.map((a) => ({
									value: a.id,
									label: `${allocationTitle(a)} por ${formatMoney(a.amount)}`
								}))}
							/>
						{/if}
						<Field label="Motivo" required hint="Por ejemplo: el bono no es ese.">
							<Textarea name="reason" rows={2} required maxlength={1000} />
						</Field>
						<div><Button type="submit">Liberar</Button></div>
					</form>
				</Disclosure>
			{/if}
			{#if suggested.length}
				<Alert tone="info" title="El sistema sugiere">
					{#each suggested as s (s.id)}
						<p>
							{allocationTitle(s)} por {formatMoney(s.amount)}: {ALLOCATION_METHOD_LABELS[
								s.method
							].toLowerCase()}.
						</p>
					{/each}
					Una sugerencia no reserva nada: para usarla, identificar el movimiento con ese bono.
				</Alert>
			{/if}
			{#if released.length}
				<Disclosure summary="Asignaciones liberadas" meta={String(released.length)}>
					<RowList label="Asignaciones liberadas">
						{#each released as a (a.id)}
							<Row
								title={allocationTitle(a)}
								detail={`Liberada el ${formatDateTime(a.released_at)}. ${a.release_reason ?? ''}`}
							>
								{#snippet trailing()}<Money value={a.amount} />{/snippet}
							</Row>
						{/each}
					</RowList>
				</Disclosure>
			{/if}
		</section>

		{#if data.detail.claims.length}
			<section aria-labelledby="avisos" class="flex flex-col gap-3">
				<h2 id="avisos" class="m-0 border-b border-border-strong pb-2 text-heading-3 text-text">
					Avisos de cobradores
				</h2>
				<RowList label="Avisos de cobradores sobre este movimiento">
					{#each data.detail.claims as c (c.id)}
						<Row
							title={`${c.collector_name ?? 'Cobrador'}, ${bonds(c.bond_numbers).toLowerCase()}`}
							detail={[
								c.operation_number ? `Operación ${c.operation_number}` : 'Sin número de operación',
								c.claimed_amount !== null ? formatMoney(c.claimed_amount) : null,
								c.match_kind === 'amount_window' ? 'coincidió por importe y fecha' : null
							]
								.filter(Boolean)
								.join(', ')}
						>
							{#snippet trailing()}<StatusBadge kind="claim" status={c.status} />{/snippet}
						</Row>
					{/each}
				</RowList>
				{#if conflicts.length && data.can.identify}
					<form
						method="POST"
						action="?/resolve"
						class="flex flex-col gap-4 rounded-md border border-border p-4"
					>
						<input type="hidden" name="_action" value="resolve" />
						<p class="text-body-sm">
							Dos avisos reclaman este movimiento. Elegir el que corresponde: los otros se retiran.
							Ningún cobrador ve el aviso del otro.
						</p>
						<RadioGroup
							legend="Aviso que corresponde"
							name="claimId"
							required
							options={[
								...conflicts.map((c) => ({
									value: c.id,
									label: `${c.collector_name ?? 'Cobrador'}, ${bonds(c.bond_numbers).toLowerCase()}`
								})),
								{
									value: 'none',
									label: 'Ninguno',
									description: 'Se retiran todos y el movimiento se asigna a mano.'
								}
							]}
						/>
						<Field label="Motivo" required>
							<Textarea name="reason" rows={2} required maxlength={1000} />
						</Field>
						<div><Button type="submit">Resolver el conflicto</Button></div>
					</form>
				{/if}
			</section>
		{/if}
	</div>

	<aside
		class="order-first flex min-w-0 flex-col gap-6 lg:sticky lg:top-20 lg:order-none lg:self-start"
		aria-label="Acciones"
	>
		<MoneySheet
			rows={[
				{ label: 'Recibido', value: m.gross_amount },
				...(applied
					? [{ label: 'Confirmado en cuotas', value: applied, kind: 'deduction' as const }]
					: []),
				...(proposed
					? [{ label: 'Asignado sin confirmar', value: proposed, kind: 'deduction' as const }]
					: []),
				...(disposed
					? [{ label: 'Devuelto o no corresponde', value: disposed, kind: 'deduction' as const }]
					: []),
				{ label: 'Resta asignar', value: m.remainder, kind: 'lead' as const }
			]}
		/>

		{#if confirmable}
			<form method="POST" action="?/confirm" class="flex flex-col gap-3">
				<input type="hidden" name="_action" value="confirm" />
				<p class="text-body-sm">
					Confirmar crea el pago de cada venta asignada por {formatMoney(proposed)}. El pago se
					aplica a la cuota y cuenta para el sorteo desde el {formatDate(countsFrom)}.
				</p>
				<Button type="submit" variant="primary">Confirmar movimiento</Button>
			</form>
		{/if}

		{#if identifiable}
			<section aria-labelledby="identificar" class="flex flex-col gap-4">
				<h2
					id="identificar"
					class="m-0 border-b border-border-strong pb-2 text-heading-3 text-text"
				>
					Identificar
				</h2>
				<form method="GET" action={base} class="flex items-end gap-2">
					<div class="min-w-0 flex-1">
						<Field label="Número de bono" error={data.lookup?.error}>
							<TextInput
								name="bono"
								inputmode="numeric"
								autocomplete="off"
								value={data.lookup?.bond ?? ''}
								required
							/>
						</Field>
					</div>
					<Button type="submit">Buscar bono</Button>
				</form>

				{#if data.lookup && !data.lookup.error}
					{#if !data.lookup.sale}
						<p class="text-body-sm" role="status">
							No hay una venta activa ni pendiente con el bono {data.lookup.bond} en esta campaña.
						</p>
					{:else}
						{@const sale = data.lookup.sale}
						{@const open = sale.installments.filter((i) => i.open > 0)}
						{@const amounts = defaults(open)}
						<div class="flex flex-col gap-1" role="status">
							<p class="font-semibold">{bonds(sale.bond_numbers)}</p>
							<p class="text-body-sm text-muted">
								{[sale.buyer_name, sale.collector_name ? `cobrador ${sale.collector_name}` : null]
									.filter(Boolean)
									.join(', ')}{sale.status === 'pending' ? '. Venta sin confirmar' : ''}
							</p>
						</div>
						{#if !open.length}
							<p class="text-body-sm">Esta venta no tiene cuotas con saldo.</p>
						{:else}
							<form method="POST" action="?/allocate" class="flex flex-col gap-3">
								<input type="hidden" name="_action" value="allocate" />
								<input type="hidden" name="saleId" value={sale.sale_id} />
								<fieldset class="flex flex-col gap-3">
									<legend class="mb-1 text-body-sm text-muted">
										Importe a aplicar en cada cuota (resta {formatMoney(m.remainder)})
									</legend>
									{#each open as i (i.id)}
										<input type="hidden" name="installmentId" value={i.id} />
										<Field
											label={`Cuota ${i.number}`}
											hint={`Vence el ${formatDate(i.due_date)}. Falta ${formatMoney(i.open)}.`}
										>
											<TextInput
												name={`amount-${i.id}`}
												inputmode="decimal"
												prefix="$"
												value={amounts[i.id]}
											/>
										</Field>
									{/each}
								</fieldset>
								<Button type="submit" variant={confirmable ? 'secondary' : 'primary'}
									>Asignar al bono</Button
								>
							</form>
						{/if}
					{/if}
				{/if}
			</section>
		{/if}

		{#if data.can.identify && m.campaign_id && !live.length && !m.reversed_at && !claimsOpen}
			<Disclosure summary="Quitar de esta campaña" defaultOpen={!!failed('campaign')}>
				<form method="POST" action="?/campaign" class="flex flex-col gap-3" data-campaign-clear>
					<input type="hidden" name="_action" value="campaign" />
					<p class="m-0 max-w-[60ch] text-body-sm">
						Una asignación que ya se liberó dejó el movimiento en esta campaña. Quitarlo lo devuelve
						a la bandeja sin campaña, para asignarlo donde corresponda.
					</p>
					<Field label="Motivo" required hint="Queda en el registro de auditoría.">
						<Textarea name="reason" rows={2} required maxlength={1000} />
					</Field>
					<div><Button type="submit">Quitar de esta campaña</Button></div>
				</form>
			</Disclosure>
		{/if}

		{#if disposable && cashDeclaration}
			<Disclosure summary="Rechazar la declaración" defaultOpen={!!failed('dispose')}>
				<form method="POST" action="?/dispose" class="flex flex-col gap-3">
					<input type="hidden" name="_action" value="dispose" />
					<input type="hidden" name="kind" value="not_applicable" />
					<p class="text-body-sm">
						Para efectivo que el cobrador no entregó. Se rechaza la declaración completa ({formatMoney(
							m.gross_amount
						)}), sus asignaciones se liberan y el cobrador ve el motivo.
					</p>
					<Field label="Motivo" required>
						<Textarea name="reason" rows={2} required maxlength={1000} />
					</Field>
					<div><Button type="submit" variant="danger">Rechazar la declaración</Button></div>
				</form>
			</Disclosure>
		{:else if disposable}
			<Disclosure summary="Devolver o marcar «no corresponde»" defaultOpen={!!failed('dispose')}>
				<div class="flex flex-col gap-6">
					<form method="POST" action="?/dispose" class="flex flex-col gap-3">
						<input type="hidden" name="_action" value="dispose" />
						<input type="hidden" name="kind" value="not_applicable" />
						<p class="text-body-sm">
							Para plata que no es de la rifa (una donación, un depósito ajeno). Sale de la bandeja
							y queda en el registro.
						</p>
						<Field label="Importe">
							<TextInput
								name="amount"
								inputmode="decimal"
								prefix="$"
								value={typed(cents(m.remainder))}
							/>
						</Field>
						<Field label="Motivo" required>
							<Textarea name="reason" rows={2} required maxlength={1000} />
						</Field>
						<div><Button type="submit" variant="danger">Marcar «no corresponde»</Button></div>
					</form>
					{#if m.method === 'transfer'}
						<form method="POST" action="?/dispose" class="flex flex-col gap-3">
							<input type="hidden" name="_action" value="dispose" />
							<input type="hidden" name="kind" value="return" />
							<p class="text-body-sm">Para registrar una transferencia de vuelta a quien pagó.</p>
							<Field label="Importe devuelto">
								<TextInput
									name="amount"
									inputmode="decimal"
									prefix="$"
									value={typed(cents(m.remainder))}
								/>
							</Field>
							<Field
								label="Referencia de la devolución"
								required
								hint="El número de la transferencia de vuelta."
							>
								<TextInput name="refundReference" required maxlength={1000} />
							</Field>
							<Field label="Motivo" required>
								<Textarea name="reason" rows={2} required maxlength={1000} />
							</Field>
							<div><Button type="submit" variant="danger">Registrar devolución</Button></div>
						</form>
					{/if}
				</div>
			</Disclosure>
		{/if}

		{#if !pending}
			<p class="text-body-sm text-muted">
				Este movimiento ya no está pendiente. Los pagos que creó se corrigen desde cada pago.
			</p>
		{/if}
	</aside>
</div>
