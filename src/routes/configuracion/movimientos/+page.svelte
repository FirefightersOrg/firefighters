<script lang="ts">
	import { enhance } from '$app/forms';
	import { resolve } from '$app/paths';
	import { institutionName } from '$lib/institution';
	import {
		Button,
		Card,
		Field,
		FormResult,
		PageHeader,
		Textarea,
		TextInput
	} from '$lib/components/ui';
	import type { PageProps } from './$types';

	let { data, form }: PageProps = $props();

	const FIELDS = [
		{ name: 'claimExpiryDays', label: 'Vencimiento de reclamos (días)' },
		{ name: 'cashMaxDaysWithoutSettlement', label: 'Antigüedad máxima del efectivo (días)' },
		{ name: 'matchWindowHours', label: 'Ventana de coincidencia (horas)' },
		{ name: 'amountTolerance', label: 'Tolerancia de centavos ($)' },
		{ name: 'reason', label: 'Motivo' }
	];

	const errors = $derived(form?.errors ?? {});
	const saved = $derived(data.settings);
	// Refill from the submitted values when the save failed (also without JavaScript).
	const shown = (name: string, fallback: string) =>
		form && !form.success && form.values
			? ((form.values as Record<string, string>)[name] ?? fallback)
			: fallback;
	let submitting = $state(false);
</script>

<svelte:head>
	<title>Configuración de movimientos - {institutionName()}</title>
</svelte:head>

<PageHeader
	title="Configuración de movimientos"
	description="Vencimientos, antigüedad del efectivo y ventanas de coincidencia del dinero recibido."
	breadcrumbs={[{ label: 'Configuración' }, { label: 'Movimientos' }]}
/>

<form
	method="POST"
	class="flex flex-col gap-6"
	use:enhance={() => {
		submitting = true;
		return async ({ update }) => {
			try {
				await update({ reset: false });
			} finally {
				submitting = false;
			}
		};
	}}
>
	<FormResult
		result={form ? { success: !!form.success, message: form.message, errors } : null}
		fields={FIELDS}
	/>

	<Card title="Umbrales y ventanas" id="settings">
		<div class="flex flex-col gap-5">
			<Field
				label={FIELDS[0].label}
				hint="Se guarda para el vencimiento de reclamos, que todavía no lo usa (entre 1 y 365)."
				error={errors.claimExpiryDays?.[0]}
				required
			>
				<TextInput
					name="claimExpiryDays"
					inputmode="numeric"
					value={shown('claimExpiryDays', String(saved.claimExpiryDays))}
					readonly={!data.canEdit}
				/>
			</Field>
			<Field
				label={FIELDS[1].label}
				hint="Se guarda para el control del efectivo en «A rendir», que todavía no lo usa (entre 1 y 365)."
				error={errors.cashMaxDaysWithoutSettlement?.[0]}
				required
			>
				<TextInput
					name="cashMaxDaysWithoutSettlement"
					inputmode="numeric"
					value={shown('cashMaxDaysWithoutSettlement', String(saved.cashMaxDaysWithoutSettlement))}
					readonly={!data.canEdit}
				/>
			</Field>
			<Field
				label={FIELDS[2].label}
				hint="Margen de fecha y hora para vincular un reclamo con un movimiento por monto (entre 1 y 168)."
				error={errors.matchWindowHours?.[0]}
				required
			>
				<TextInput
					name="matchWindowHours"
					inputmode="numeric"
					value={shown('matchWindowHours', String(saved.matchWindowHours))}
					readonly={!data.canEdit}
				/>
			</Field>
			<Field label={FIELDS[3].label} hint="Todavía no se usa. Se habilita más adelante.">
				<!-- No name: never submitted. The action keeps the stored value. -->
				<TextInput
					inputmode="decimal"
					prefix="$"
					value={saved.amountTolerance.replace('.', ',')}
					readonly
				/>
			</Field>
			{#if data.canEdit}
				<Field
					label={FIELDS[4].label}
					hint="Queda registrado en la auditoría junto con los valores anteriores y nuevos."
					error={errors.reason?.[0]}
					required
				>
					<Textarea name="reason" rows={2} value={shown('reason', '')} />
				</Field>
			{/if}
		</div>
	</Card>

	{#if data.canEdit}
		<div class="flex flex-wrap gap-2">
			<Button type="submit" variant="primary" loading={submitting}>
				{submitting ? 'Guardando…' : 'Guardar'}
			</Button>
		</div>
	{:else}
		<p class="m-0 text-body-sm text-muted">
			Estos valores solo los puede cambiar quien tiene permiso de configuración de movimientos.
		</p>
	{/if}
</form>

{#if data.canEdit}
	<p class="mt-8 text-body-sm" data-legacy-link>
		Pagos cargados antes del registro de movimientos:
		<a class="underline" href={resolve('/configuracion/movimientos/registro-anterior')}
			>Registro anterior de pagos</a
		>.
	</p>
{/if}
