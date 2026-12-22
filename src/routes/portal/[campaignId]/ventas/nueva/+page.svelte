<script lang="ts">
	import { untrack } from 'svelte';
	import { resolve } from '$app/paths';
	import {
		Button,
		Field,
		Select,
		TextInput,
		Checkbox,
		Alert,
		PageHeader,
		Pagination
	} from '$lib/components/ui';
	import { formatMoney } from '$lib/format';
	import type { PageProps } from './$types';
	let { data, form }: PageProps = $props();
	let buyerMode = $state(untrack(() => form?.values.buyerMode ?? 'existing'));
	const v = $derived(form?.values);
	const choices = $derived(
		data.buyers.map((b) => ({
			value: b.buyer_id,
			label: `${b.display_name}${b.phone ? ` (${b.phone})` : ''}`
		}))
	);
	const base = $derived(
		resolve('/portal/[campaignId]/ventas/nueva', { campaignId: data.campaign.id })
	);
	const pageHref = (page: number) =>
		`${base}?bono=${data.bond.id}&comprador=${encodeURIComponent(data.search)}&page=${page}`;
</script>

<svelte:head><title>Registrar venta - {data.campaign.name}</title></svelte:head>
<PageHeader
	title="Registrar venta"
	description={`Bono ${data.bond.baseNumbers.join(', ')}. ${formatMoney(data.bond.totalValue)}.`}
/>
<div class="flex max-w-form flex-col gap-6">
	<Alert tone="info" title="Pendiente de confirmación"
		>El bono queda reservado. La administración debe confirmar la venta para que participe en los
		sorteos. Una vez enviada, solo el personal puede corregirla.</Alert
	>
	{#if form?.message}<Alert
			tone={form.duplicate ? 'warning' : 'danger'}
			title={form.duplicate ? 'Posible comprador duplicado' : 'Revisar la venta'}
			>{form.message}</Alert
		>{/if}
	<form method="GET" class="flex flex-wrap items-end gap-3">
		<input type="hidden" name="bono" value={data.bond.id} />
		<Field label="Buscar comprador propio"><TextInput name="comprador" value={data.search} /></Field
		>
		<Button type="submit">Buscar</Button>
	</form>
	{#if Number(data.buyers[0]?.total_count ?? 0) > 100}
		<p class="text-body-sm text-muted">
			Se muestran {data.buyers.length} de {data.buyers[0].total_count} compradores. Usar la búsqueda o
			cambiar de página.
		</p>
		<Pagination
			page={data.page}
			pageCount={Math.ceil(Number(data.buyers[0].total_count) / 100)}
			hrefFor={pageHref}
		/>
	{/if}
	<form
		method="POST"
		action={`${base}?/registrar&bono=${data.bond.id}`}
		class="flex flex-col gap-5"
	>
		<input type="hidden" name="bondId" value={data.bond.id} />
		<input type="hidden" name="requestKey" value={v?.requestKey || data.requestKey} />
		<Field label="Comprador"
			><Select
				name="buyerMode"
				bind:value={buyerMode}
				options={[
					{ value: 'existing', label: 'Elegir comprador propio' },
					{ value: 'new', label: 'Crear comprador nuevo' }
				]}
			/></Field
		>
		{#if buyerMode === 'new'}
			<Field label="Nombre" required
				><TextInput name="firstName" value={v?.firstName ?? ''} autocomplete="given-name" /></Field
			>
			<Field label="Apellido" optional
				><TextInput name="lastName" value={v?.lastName ?? ''} autocomplete="family-name" /></Field
			>
			<Field label="Teléfono" required
				><TextInput name="phone" type="tel" value={v?.phone ?? ''} autocomplete="tel" /></Field
			>
			<Field label="Dirección" optional
				><TextInput name="address" value={v?.address ?? ''} autocomplete="street-address" /></Field
			>
			<Field label="Documento" optional
				><TextInput name="document" value={v?.document ?? ''} /></Field
			>
		{:else}
			<Field label="Comprador propio" required
				><Select
					name="buyerId"
					value={v?.buyerId ?? ''}
					options={choices}
					placeholder="Elegir comprador"
				/></Field
			>
			{#if !data.buyers.length}<p class="text-body-sm text-muted">
					No hay compradores propios para esta búsqueda. Se puede crear uno nuevo.
				</p>{/if}
		{/if}
		<Field label="Forma de pago" required
			><Select
				name="paymentMode"
				value={v?.paymentMode ?? 'installments'}
				options={[
					{ value: 'installments', label: `En ${data.campaign.installmentCount} cuotas` },
					{ value: 'full_payment', label: 'Pago total' }
				]}
			/></Field
		>
		<Field label="Fecha de venta" required
			><TextInput
				name="saleDate"
				type="date"
				value={v?.saleDate ?? data.today}
				max={data.today}
			/></Field
		>
		<Field label="Primer vencimiento" required hint="Entre la fecha de venta y un año después."
			><TextInput name="firstDueDate" type="date" value={v?.firstDueDate ?? data.today} /></Field
		>
		<Checkbox
			name="collectInitial"
			checked={form?.collectInitial ?? false}
			label="Enviar también el cobro en efectivo de la primera cuota o del pago total"
			description="Solo para cobros en efectivo. El cobro queda enviado como borrador. Incluirlo en una rendición confirma la venta; el cobro se confirma al cerrar la rendición. Si el comprador pagó por transferencia, se avisa con «Avisar transferencia» una vez aprobada la venta."
		/>
		{#if form?.duplicate}<input type="hidden" name="continueDuplicate" value="1" />{/if}
		<div class="flex flex-wrap gap-3">
			<Button type="submit" variant="primary"
				>{form?.duplicate ? 'Continuar con comprador nuevo' : 'Enviar venta'}</Button
			>
			<Button href={resolve('/portal/[campaignId]/bonos', { campaignId: data.campaign.id })}
				>Cancelar</Button
			>
		</div>
	</form>
</div>
