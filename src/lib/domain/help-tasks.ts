/**
 * Content of the help page (`/ayuda`, SAN-241). The only place to add or change a task: the page,
 * the navigation entry and the permission filter are all built from this list.
 *
 * Tasks are in the order the work happens. The video of a task is `static/tutorial/<slug>.mp4`,
 * with an optional poster `static/tutorial/<slug>.jpg`; while the file is missing the page shows
 * the steps with «Video próximamente». Step texts quote the real button and section names.
 */
import type { PermissionCode } from '$lib/server/auth/permission-codes';

export interface HelpTask {
	/** Stable id, used in the URL (`?tarea=`). */
	id: string;
	title: string;
	/** Any one of these shows the task. */
	anyOf?: readonly PermissionCode[];
	/** All of these are needed to show the task. */
	allOf?: readonly PermissionCode[];
	/** Three to five short steps. */
	steps: readonly string[];
	/** File name (without extension) of the video and its poster. */
	video: string;
}

export const HELP_TASKS: readonly HelpTask[] = [
	{
		id: 'crear-campana',
		title: 'Crear una campaña',
		allOf: ['campaign.create'],
		video: 'crear-campana',
		steps: [
			'En «Campañas», elegir «Nueva campaña».',
			'Completar «Nombre», «Fecha de inicio» y «Fecha de fin».',
			'En «Reglas», definir el valor del bono, las cuotas, la numeración y el código de barras.',
			'Elegir «Crear campaña». Las reglas se cambian en «Datos y reglas» hasta activarla o cargar el primer bono.'
		]
	},
	{
		id: 'activar-campana',
		title: 'Activar la campaña',
		allOf: ['campaign.update_rules'],
		video: 'activar-campana',
		steps: [
			'Verificar que la campaña tenga fecha de inicio y de fin.',
			'En el inicio de la campaña, buscar la tarjeta «Estado».',
			'Elegir «Activar».',
			'Confirmar con «Activar campaña». Las reglas quedan congeladas.'
		]
	},
	{
		id: 'cargar-bonos',
		title: 'Cargar los bonos',
		allOf: ['bond.create'],
		video: 'cargar-bonos',
		steps: [
			'Entrar en «Bonos» y elegir «Cargar bono».',
			'Escribir el «Número base» y, si hace falta, el código de barras.',
			'Elegir «Guardar y cargar otro» y seguir con el próximo. Al terminar, «Listo».',
			'Para muchos a la vez: «Escanear bonos» o «Importar archivo».'
		]
	},
	{
		id: 'cobradores',
		title: 'Sumar cobradores',
		allOf: ['collector.manage'],
		video: 'cobradores',
		steps: [
			'Entrar en «Cobradores».',
			'Elegir «Nuevo cobrador».',
			'Completar el nombre y el teléfono.',
			'Si tiene usuario, elegirlo en «Usuario vinculado».',
			'Elegir «Guardar cobrador».'
		]
	},
	{
		id: 'entregar-bonos',
		title: 'Entregar bonos a un cobrador',
		allOf: ['bond.assign'],
		video: 'entregar-bonos',
		steps: [
			'Entrar en «Entregas» y elegir «Nueva entrega».',
			'Elegir el cobrador.',
			'Agregar los bonos por número o por rango.',
			'Elegir «Entregar … bonos a …».',
			'Elegir «Imprimir» para sacar el remito.'
		]
	},
	{
		id: 'venta',
		title: 'Registrar una venta',
		allOf: ['sale.create'],
		video: 'venta',
		steps: [
			'Entrar en «Ventas» y elegir «Registrar venta».',
			'Buscar el bono por su número.',
			'Buscar al comprador o elegir «Crear comprador».',
			'Elegir la modalidad de pago y la fecha.',
			'Elegir «Confirmar venta».'
		]
	},
	{
		id: 'pagos',
		title: 'Cargar pagos',
		allOf: ['payment.create', 'settlement.update_open'],
		video: 'pagos',
		steps: [
			'Entrar en «Rendiciones» y elegir «Abrir rendición» del cobrador.',
			'Escribir el número del bono que pagó y elegir «Buscar».',
			'Revisar las cuotas, la fecha y el método de pago.',
			'Elegir «Agregar pago».'
		]
	},
	{
		id: 'rendicion',
		title: 'Cerrar una rendición',
		allOf: ['settlement.close'],
		video: 'rendicion',
		steps: [
			'En «Rendiciones», abrir la rendición del cobrador.',
			'Incluir o rechazar los cobros que envió.',
			'Revisar los totales y el efectivo que se entrega.',
			'Elegir «Cerrar rendición» y confirmar.',
			'Elegir «Imprimir remito de rendición».'
		]
	},
	{
		id: 'transferencia',
		title: 'Registrar una transferencia',
		allOf: ['movement.create'],
		video: 'transferencia',
		steps: [
			'En «Movimientos recibidos», elegir «Cargar transferencia».',
			'Completar el importe y la fecha del pago.',
			'Abrir el movimiento y, en «Identificar», buscar el bono.',
			'Elegir «Asignar al bono».',
			'Elegir «Confirmar movimiento».'
		]
	},
	{
		id: 'sorteo',
		title: 'Crear un sorteo',
		allOf: ['draw.create'],
		video: 'sorteo',
		steps: [
			'Entrar en «Sorteos» y elegir «Nuevo sorteo».',
			'Completar el tipo, el nombre y la fecha.',
			'Definir el «Corte de pagos» y la «Cuota requerida».',
			'Elegir «Crear sorteo».'
		]
	},
	{
		id: 'padron',
		title: 'Generar y congelar el padrón',
		anyOf: ['draw.generate_roster', 'draw.freeze_roster'],
		video: 'padron',
		steps: [
			'En «Sorteos», abrir el sorteo.',
			'Elegir «Generar padrón».',
			'Revisar con «Ver padrón» quiénes están habilitados.',
			'Escribir el motivo, confirmar y elegir «Congelar padrón». No se puede deshacer.'
		]
	},
	{
		id: 'ganadores',
		title: 'Cargar los ganadores',
		allOf: ['draw.load_winner'],
		video: 'ganadores',
		steps: [
			'Con el padrón congelado, abrir el sorteo y entrar en los premios.',
			'Si falta el premio, completarlo y elegir «Crear premio».',
			'Escribir el número ganador y elegir «Validar contra el padrón congelado».',
			'Adjudicar el premio o dejarlo sin adjudicar.',
			'Volver al sorteo y elegir «Completar sorteo».'
		]
	}
];

/** Tasks the holder of `permissions` can carry out, in work order. */
export function helpTasksFor(permissions: readonly string[]): HelpTask[] {
	const has = (code: PermissionCode) => permissions.includes(code);
	return HELP_TASKS.filter(
		(task) => (task.anyOf?.some(has) ?? true) && (task.allOf?.every(has) ?? true)
	);
}

export interface HelpMedia {
	video: string | null;
	poster: string | null;
}

/** URLs of a task's video and poster, only for the files that exist in `static/tutorial/`. */
export function helpMedia(slug: string, files: readonly string[]): HelpMedia {
	const url = (name: string) => (files.includes(name) ? `/tutorial/${name}` : null);
	const video = url(`${slug}.mp4`);
	return { video, poster: video ? url(`${slug}.jpg`) : null };
}
