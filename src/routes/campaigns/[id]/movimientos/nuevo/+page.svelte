<script lang="ts">
	import { resolve } from '$app/paths';
	import {
		Alert,
		Button,
		Field,
		FormErrorSummary,
		PageHeader,
		Select,
		TextInput,
		Textarea
	} from '$lib/components/ui';
	import type { PageProps } from './$types';

	let { data, form }: PageProps = $props();
	const value = (name: string) =>
		(form?.values as Record<string, string> | undefined)?.[name] ?? '';
	const fieldError = (name: string) =>
		(form?.errors as Record<string, string[] | undefined> | undefined)?.[name]?.[0] ?? null;
	const inbox = $derived(resolve('/campaigns/[id]/movimientos', { id: data.campaign.id }));
</script>

<svelte:head><title>Cargar transferencia - {data.campaign.name}</title></svelte:head>

<PageHeader
	title="Cargar transferencia"
	description="Para una transferencia que llegó a la cuenta y todavía no está en la bandeja. Después se identifica a qué bono corresponde."
	breadcrumbs={[
		{ label: data.campaign.name, href: resolve('/campaigns/[id]', { id: data.campaign.id }) },
		{ label: 'Movimientos recibidos', href: inbox },
		{ label: 'Cargar transferencia' }
	]}
/>

<form method="POST" class="flex max-w-xl flex-col gap-5" novalidate>
	<input type="hidden" name="requestKey" value={data.requestKey} />
	{#if form?.errors && Object.keys(form.errors).length}
		<FormErrorSummary
			errors={form.errors}
			fields={[
				{ name: 'amount', label: 'Importe' },
				{ name: 'paidDate', label: 'Fecha del pago' },
				{ name: 'paidTime', label: 'Hora' },
				{ name: 'operationNumber', label: 'Número de operación' },
				{ name: 'concept', label: 'Concepto' },
				{ name: 'reportedCollectorId', label: 'Cobrador que avisó' }
			]}
		/>
	{:else if form?.message}
		<Alert tone="danger">{form.message}</Alert>
	{/if}
	<Field label="Importe" required error={fieldError('amount')}>
		<TextInput name="amount" inputmode="decimal" prefix="$" required value={value('amount')} />
	</Field>
	<div class="grid gap-5 sm:grid-cols-2">
		<Field label="Fecha del pago" required error={fieldError('paidDate')}>
			<TextInput
				name="paidDate"
				type="date"
				required
				max={data.today}
				value={value('paidDate') || data.today}
			/>
		</Field>
		<Field
			label="Hora"
			optional
			hint="Si el comprobante la trae. Ayuda a cruzar el aviso del cobrador."
			error={fieldError('paidTime')}
		>
			<TextInput name="paidTime" type="time" value={value('paidTime')} />
		</Field>
	</div>
	<Field
		label="Número de operación"
		optional
		hint="El del extracto o el comprobante. Si coincide con un aviso de un cobrador, se identifica solo."
		error={fieldError('operationNumber')}
	>
		<TextInput name="operationNumber" autocomplete="off" mono value={value('operationNumber')} />
	</Field>
	<Field
		label="Cuenta que recibió"
		optional
		hint="Por ejemplo: Banco Provincia o Mercado Pago. Si hay número de operación y se deja vacía, se usa la cuenta de Bomberos."
	>
		<TextInput name="receivingAccount" value={value('receivingAccount')} maxlength={200} />
	</Field>
	<Field
		label="Concepto"
		optional
		hint="Tal como figura. Si nombra un bono y el importe cubre justo una o más de sus cuotas pendientes, empezando por la más antigua, se le asigna. Después una persona lo confirma."
		error={fieldError('concept')}
	>
		<Textarea name="concept" rows={2} maxlength={200} value={value('concept')} />
	</Field>
	{#if data.collectors.length}
		<Field
			label="Cobrador que avisó"
			optional
			hint="Si un cobrador avisó de esta transferencia. Después se puede buscar en la bandeja por ese cobrador. No asigna la plata a ningún bono."
			error={fieldError('reportedCollectorId')}
		>
			<Select
				name="reportedCollectorId"
				value={value('reportedCollectorId')}
				options={[
					{ value: '', label: 'Ninguno' },
					...data.collectors.map((collector) => ({
						value: collector.id,
						label: collector.displayName
					}))
				]}
			/>
		</Field>
	{/if}
	<div class="flex flex-wrap gap-3">
		<Button type="submit" variant="primary">Cargar transferencia</Button>
		<Button href={inbox} variant="ghost">Cancelar</Button>
	</div>
</form>
