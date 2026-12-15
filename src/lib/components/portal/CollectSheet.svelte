<script lang="ts" module>
	/** What the sheet needs to know about the installment being collected. */
	export interface CollectTarget {
		/** The sale's `registrar` action, resolved by the caller. */
		action: string;
		installmentId: string;
		installmentNumber: number;
		/** The bond as printed («0068»). */
		bond: string;
		buyerName: string;
		/** What can still be sent for this installment, as a decimal string («10000.00»). */
		available: string;
		/**
		 * SAN-222: the other installments of the same sale that can still receive money. A transfer may
		 * cover several of them; without this list (or with none) the sheet collects just this one.
		 */
		others?: { installmentId: string; installmentNumber: number; available: string }[];
	}

	/** The `registrar` action's answer when a submission failed. */
	export interface CollectResult {
		message?: string;
		errors?: Record<string, string[] | undefined>;
		values?: Record<string, string>;
	}
</script>

<script lang="ts">
	import {
		Alert,
		Checkbox,
		Dialog,
		Field,
		SegmentedControl,
		Textarea,
		TextInput
	} from '$lib/components/ui';
	import { centsToDecimalString, formatMoneyInput, parseMoneyInput } from '$lib/domain/money';
	import { PAYMENT_METHOD_LABELS } from '$lib/domain/payments';
	import { formatMoney } from '$lib/format';

	/**
	 * «Cobrar»: sends the collection of one installment (SAN-147), from the list of what there is to
	 * collect or from the sale. It is a sheet with the amount, cash and today already filled in, so the
	 * usual case is one tap to open it and one to send it. It posts to the sale's own `registrar`
	 * action. Cash stays «a rendir» until it is handed in; a transfer is a notice (S1-13) with what
	 * the receipt shows: the operation number, or the time, so the system can find the transfer.
	 * Nothing can be edited from here once sent.
	 */
	let {
		target,
		today,
		noteMax,
		requestKey,
		result = null,
		onClose
	}: {
		/**
		 * The installment to collect. The caller renders the sheet while there is one, keyed by the
		 * installment, so each opening starts from that installment's values.
		 */
		target: CollectTarget;
		/** Buenos Aires today, `YYYY-MM-DD`: default and upper bound of the date. */
		today: string;
		noteMax: number;
		requestKey: string;
		/** The action's answer for this installment, when it came back with an error. */
		result?: CollectResult | null;
		onClose: () => void;
	} = $props();

	const methodOptions = [
		{ value: 'cash', label: PAYMENT_METHOD_LABELS.cash },
		{ value: 'transfer', label: PAYMENT_METHOD_LABELS.transfer }
	];
	// The initial values are intentional: what the server sent back, or the installment's defaults.
	// svelte-ignore state_referenced_locally
	let amount = $state(
		result?.values?.amount ??
			(parseMoneyInput(target.available) ? formatMoneyInput(target.available) : '')
	);
	// svelte-ignore state_referenced_locally
	let method = $state(result?.values?.paymentMethod ?? 'cash');
	// svelte-ignore state_referenced_locally
	let date = $state(result?.values?.paymentDate ?? today);
	// svelte-ignore state_referenced_locally
	let note = $state(result?.values?.note ?? '');
	// svelte-ignore state_referenced_locally
	let operationNumber = $state(result?.values?.operationNumber ?? '');
	// svelte-ignore state_referenced_locally
	let paidTime = $state(result?.values?.paidTime ?? '');
	const transfer = $derived(method === 'transfer');
	let touched = $state(false);

	// SAN-222: one transfer that covers several installments. `parts` holds the amount of every picked
	// OTHER installment (by id); `ownPart` is the amount of this one. Nothing is sent unless one is picked.
	const others = $derived(target.others ?? []);
	type SavedPart = { id: string; amount: string };
	const saved: SavedPart[] = (() => {
		try {
			const raw = JSON.parse(result?.values?.applications ?? '[]');
			return Array.isArray(raw) ? raw : [];
		} catch {
			return [];
		}
	})();
	// svelte-ignore state_referenced_locally
	let ownPart = $state(
		saved.find((x) => x.id === target.installmentId)?.amount ??
			(parseMoneyInput(target.available) ? formatMoneyInput(target.available) : '')
	);
	let parts = $state<Record<string, string>>(
		Object.fromEntries(
			saved
				.filter(
					(x) => x.id !== target.installmentId && others.some((o) => o.installmentId === x.id)
				)
				.map((x) => [x.id, x.amount])
		)
	);
	const pickedOthers = $derived(others.filter((o) => o.installmentId in parts));
	const multi = $derived(transfer && pickedOthers.length > 0);
	// Until the collector types the transfer amount, it follows the sum of the picked installments.
	let amountEdited = $state(false);
	const pick = (o: (typeof others)[number], on: boolean) => {
		touched = true;
		if (on) parts[o.installmentId] = formatMoneyInput(o.available);
		else delete parts[o.installmentId];
		if (!amountEdited) {
			const total =
				(partCents(ownPart) ?? 0) +
				Object.values(parts).reduce((n, v) => n + (partCents(v) ?? 0), 0);
			if (total > 0) amount = formatMoneyInput(centsToDecimalString(total));
		}
	};
	const partCents = (value: string | undefined) => parseMoneyInput(value ?? '');
	const partsTotal = $derived(
		(partCents(ownPart) ?? 0) +
			pickedOthers.reduce((n, o) => n + (partCents(parts[o.installmentId]) ?? 0), 0)
	);

	const cents = $derived(parseMoneyInput(amount));
	const availableCents = $derived(parseMoneyInput(target.available) ?? 0);
	const localErrors = $derived.by(() => {
		const errors: Record<string, string> = {};
		if (cents === null || cents <= 0) errors.amount = 'Ingresar un importe mayor que cero.';
		else if (multi && partsTotal !== cents)
			errors.amount = `Las cuotas suman ${formatMoney(centsToDecimalString(partsTotal), { decimals: 'always' })} y la transferencia es de ${formatMoney(centsToDecimalString(cents), { decimals: 'always' })}. Deben coincidir.`;
		else if (!multi && cents > availableCents)
			errors.amount = `El importe no puede superar ${formatMoney(target.available, { decimals: 'always' })}.`;
		if (multi) {
			const check = (key: string, value: string | undefined, available: string) => {
				const c = partCents(value);
				if (c === null || c <= 0) errors[key] = 'Ingresar un importe mayor que cero.';
				else if (c > (parseMoneyInput(available) ?? 0))
					errors[key] =
						`El importe no puede superar ${formatMoney(available, { decimals: 'always' })}.`;
			};
			check('part:own', ownPart, target.available);
			for (const o of pickedOthers)
				check(`part:${o.installmentId}`, parts[o.installmentId], o.available);
		}
		if (!date) errors.paymentDate = 'Ingresar la fecha del cobro.';
		else if (date > today) errors.paymentDate = 'La fecha del cobro no puede ser futura.';
		if (transfer) {
			if (!operationNumber.trim() && !paidTime)
				errors.paidTime = 'Escribir la hora del comprobante, o arriba el número de operación.';
		} else if ([...note].length > noteMax)
			errors.note = `La nota admite hasta ${noteMax} caracteres.`;
		return errors;
	});
	const invalid = $derived(Object.keys(localErrors).length > 0);
	const err = (name: string) =>
		(touched ? localErrors[name] : undefined) ?? (touched ? null : result?.errors?.[name]?.[0]);
</script>

<Dialog
	open
	{onClose}
	action={target.action}
	title={multi
		? `Avisar una transferencia de ${pickedOthers.length + 1} cuotas del bono ${target.bond}`
		: `Cobrar la cuota ${target.installmentNumber} del bono ${target.bond}`}
	description={transfer
		? `${target.buyerName}. Se avisa la transferencia con los datos del comprobante; administración la confirma cuando llega. Una vez enviado, no se puede editar.`
		: `${target.buyerName}. El efectivo queda en mi poder hasta rendirlo; administración confirma el cobro. Una vez enviado, no se puede editar.`}
	confirmLabel={invalid || cents === null
		? transfer
			? 'Avisar transferencia'
			: 'Enviar cobro'
		: `${transfer ? 'Avisar transferencia' : 'Enviar cobro'} de ${formatMoney(centsToDecimalString(cents))}`}
	confirmDisabled={invalid}
>
	<input type="hidden" name="installmentId" value={target.installmentId} />
	<input type="hidden" name="requestKey" value={requestKey} />
	{#if result?.message && !touched}
		<Alert tone="danger">{result.message}</Alert>
	{/if}
	<Field
		label="Importe"
		id="collect-amount"
		required
		hint={multi
			? 'Total de la transferencia, el que figura en el comprobante.'
			: `Hasta ${formatMoney(target.available, { decimals: 'always' })}`}
		error={err('amount')}
	>
		<TextInput
			name="amount"
			inputmode="decimal"
			prefix="$"
			bind:value={amount}
			oninput={() => {
				touched = true;
				amountEdited = true;
			}}
			class="text-right tabular-nums"
		/>
	</Field>
	<SegmentedControl
		legend="Medio"
		name="paymentMethod"
		options={methodOptions}
		bind:value={method}
	/>
	{#if transfer && others.length > 0}
		<fieldset class="m-0 flex min-w-0 flex-col gap-2 border-0 p-0" data-installment-picker>
			<legend class="mb-1 p-0 text-label text-text">Cuotas que cubre la transferencia</legend>
			<p class="m-0 text-body-sm text-muted">
				Esta transferencia cubre la cuota {target.installmentNumber}. Marcar las otras cuotas de la
				venta que también paga y repartir el importe.
			</p>
			{#each others as o (o.installmentId)}
				<Checkbox
					label="Cuota {o.installmentNumber}"
					description="Saldo {formatMoney(o.available, { decimals: 'always' })}"
					checked={o.installmentId in parts}
					onchange={(e) => pick(o, e.currentTarget.checked)}
				/>
			{/each}
			{#if multi}
				<div class="flex flex-col gap-3" data-split>
					<input type="hidden" name="appInstallmentId" value={target.installmentId} />
					<Field
						label="Importe de la cuota {target.installmentNumber}"
						id="collect-part-own"
						required
						hint="Hasta {formatMoney(target.available, { decimals: 'always' })}"
						error={err('part:own')}
					>
						<TextInput
							name="appAmount"
							inputmode="decimal"
							prefix="$"
							bind:value={ownPart}
							oninput={() => (touched = true)}
							class="text-right tabular-nums"
						/>
					</Field>
					{#each pickedOthers as o (o.installmentId)}
						<input type="hidden" name="appInstallmentId" value={o.installmentId} />
						<Field
							label="Importe de la cuota {o.installmentNumber}"
							id="collect-part-{o.installmentNumber}"
							required
							hint="Hasta {formatMoney(o.available, { decimals: 'always' })}"
							error={err(`part:${o.installmentId}`)}
						>
							<TextInput
								name="appAmount"
								inputmode="decimal"
								prefix="$"
								bind:value={parts[o.installmentId]}
								oninput={() => (touched = true)}
								class="text-right tabular-nums"
							/>
						</Field>
					{/each}
					<p
						class="m-0 text-body-sm tabular-nums {cents !== null && partsTotal === cents
							? 'text-muted'
							: 'text-danger-text'}"
						role="status"
						data-split-total
					>
						Suman {formatMoney(centsToDecimalString(partsTotal), { decimals: 'always' })} de {cents ===
						null
							? '—'
							: formatMoney(centsToDecimalString(cents), { decimals: 'always' })}
					</p>
				</div>
			{/if}
		</fieldset>
	{/if}
	{#if transfer}
		<Field
			label="Número de operación"
			id="collect-operation"
			optional
			hint="El que figura en el comprobante. Con el número, la transferencia se encuentra sola."
			error={err('operationNumber')}
		>
			<TextInput
				name="operationNumber"
				autocomplete="off"
				maxlength={60}
				bind:value={operationNumber}
				oninput={() => (touched = true)}
			/>
		</Field>
	{/if}
	<div class={transfer ? 'grid grid-cols-[minmax(0,1fr)_8rem] gap-3' : ''}>
		<Field
			label={transfer ? 'Fecha de la transferencia' : 'Fecha del cobro'}
			id="collect-date"
			required
			error={err('paymentDate')}
		>
			<TextInput
				name="paymentDate"
				type="date"
				max={today}
				bind:value={date}
				oninput={() => (touched = true)}
			/>
		</Field>
		{#if transfer}
			<Field
				label="Hora"
				id="collect-time"
				required={!operationNumber.trim()}
				optional={Boolean(operationNumber.trim())}
				error={err('paidTime')}
			>
				<TextInput
					name="paidTime"
					type="time"
					bind:value={paidTime}
					oninput={() => (touched = true)}
				/>
			</Field>
		{/if}
	</div>
	{#if transfer}
		<p class="m-0 text-body-sm text-muted">
			Sin número de operación, se busca una transferencia del mismo importe cerca de esa hora.
		</p>
	{:else}
		<Field
			label="Nota"
			id="collect-note"
			optional
			hint="Hasta {noteMax} caracteres."
			error={err('note')}
		>
			<Textarea name="note" rows={2} bind:value={note} oninput={() => (touched = true)} />
		</Field>
	{/if}
</Dialog>
