/**
 * Content of the help page (`/ayuda`, SAN-241). The only place to add or change a task: the page,
 * the navigation entry and the permission filter are all built from this list.
 *
 * Tasks are in the order the work happens, administration first and then the collector portal. The video of a task is `static/tutorial/<slug>.mp4`,
 * with an optional poster `static/tutorial/<slug>.jpg`; while the file is missing the page shows
 * the steps with «Video próximamente». Step texts quote the real button and section names.
 */
import type { PermissionCode } from '$lib/server/auth/permission-codes';

/** The two kinds of work: the office screens and the collector portal (on a phone). */
export type HelpGroup = 'admin' | 'collector';

export const HELP_GROUP_TITLES: Record<HelpGroup, string> = {
	admin: 'Administración',
	collector: 'Portal del cobrador'
};

export interface HelpTask {
	/** Videos of the `collector` group are recorded on a phone (portrait). */
	group: HelpGroup;
	/** Stable id, used in the URL (`?tarea=`). */
	id: string;
	title: string;
	/** Any one of these shows the task. */
	anyOf?: readonly PermissionCode[];
	/** All of these are needed to show the task. */
	allOf?: readonly PermissionCode[];
	/** Three to five short steps. */
	steps: readonly string[];
	/**
	 * Second of the video where each step starts, one per step: the page uses them as chapters.
	 * Read from the captions of the recorded video; update them when it is recorded again.
	 */
	times: readonly number[];
	/** File name (without extension) of the video and its poster. */
	video: string;
}

export const HELP_TASKS: readonly HelpTask[] = [
	{
		id: 'crear-campana',
		group: 'admin',
		title: 'Crear una campaña',
		allOf: ['campaign.create'],
		video: 'crear-campana',
		times: [2.25, 5.25, 12.75, 29],
		steps: [
			'En «Campañas», elegir «Nueva campaña».',
			'Completar «Nombre», «Fecha de inicio» y «Fecha de fin».',
			'En «Reglas», definir el valor del bono, las cuotas, la numeración y el código de barras.',
			'Elegir «Crear campaña». Las reglas se cambian en «Datos y reglas» hasta activarla o cargar el primer bono.'
		]
	},
	{
		id: 'activar-campana',
		group: 'admin',
		title: 'Activar la campaña',
		allOf: ['campaign.update_rules'],
		video: 'activar-campana',
		times: [2, 5.25, 7, 8.5],
		steps: [
			'Verificar que la campaña tenga fecha de inicio y de fin.',
			'En el inicio de la campaña, buscar la tarjeta «Estado».',
			'Elegir «Activar».',
			'Confirmar con «Activar campaña». Las reglas quedan congeladas.'
		]
	},
	{
		id: 'cargar-bonos',
		group: 'admin',
		title: 'Cargar los bonos',
		allOf: ['bond.create'],
		video: 'cargar-bonos',
		times: [2.25, 7, 10.75, 25],
		steps: [
			'Entrar en «Bonos» y elegir «Cargar bono».',
			'Escribir el «Número base» y, si hace falta, el código de barras.',
			'Elegir «Guardar y cargar otro» y seguir con el próximo. Al terminar, «Listo».',
			'Para muchos a la vez: «Escanear bonos» o «Importar archivo».'
		]
	},
	{
		id: 'cobradores',
		group: 'admin',
		title: 'Sumar cobradores',
		allOf: ['collector.manage'],
		video: 'cobradores',
		times: [2.25, 5.75, 8.5, 14.5, 18],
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
		group: 'admin',
		title: 'Entregar bonos a un cobrador',
		allOf: ['bond.assign'],
		video: 'entregar-bonos',
		times: [2.25, 7.25, 10, 18.75, 22.5],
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
		group: 'admin',
		title: 'Registrar una venta',
		allOf: ['sale.create'],
		video: 'venta',
		times: [2.25, 7.25, 12.5, 24.25, 29.25],
		steps: [
			'En «Ventas», elegir «Registrar venta».',
			'Escribir el número del bono y elegir «Buscar». El bono tiene que estar entregado a un cobrador.',
			'Buscar al comprador, o abrir «Crear un comprador» y elegir «Crear comprador».',
			'Elegir «Pago total» o «En cuotas» y la fecha de venta.',
			'Elegir «Confirmar venta del bono … a …».'
		]
	},
	{
		id: 'pagos',
		group: 'admin',
		title: 'Cargar pagos',
		allOf: ['payment.create', 'settlement.update_open'],
		video: 'pagos',
		times: [2.25, 12.5, 17.75, 21],
		steps: [
			'En «Rendiciones», elegir «Abrir rendición», elegir el cobrador y confirmar.',
			'Escribir el «Número del bono que pagó» y elegir «Buscar».',
			'Revisar las cuotas, la «Fecha del pago» y el «Método de pago».',
			'Elegir «Agregar pago de …».'
		]
	},
	{
		id: 'rendicion',
		group: 'admin',
		title: 'Cerrar una rendición',
		allOf: ['settlement.close'],
		video: 'rendicion',
		times: [2.25, 7.25, 9.5, 14, 20],
		steps: [
			'En «Rendiciones», abrir la rendición del cobrador.',
			'Si hay «Cobros que envió» o «Confirmados sin rendir», incluirlos o rechazar los que no correspondan.',
			'Revisar los totales y el efectivo que se entrega.',
			'Elegir «Cerrar rendición» y confirmar. No se vuelve a abrir.',
			'Elegir «Imprimir remito de rendición».'
		]
	},
	{
		id: 'transferencia',
		group: 'admin',
		title: 'Registrar una transferencia',
		allOf: ['movement.create'],
		video: 'transferencia',
		times: [2.25, 7.75, 19.5, 25, 29.25],
		steps: [
			'En «Movimientos recibidos», elegir «Cargar transferencia».',
			'Completar el importe, la fecha y el número de operación, y elegir «Cargar transferencia».',
			'En «Identificar», escribir el número de bono y elegir «Buscar bono». Si el concepto ya lo nombraba y el importe coincide, viene asignado.',
			'Revisar el importe de la cuota y elegir «Asignar al bono».',
			'Elegir «Confirmar movimiento».'
		]
	},
	{
		id: 'sorteo',
		group: 'admin',
		title: 'Crear un sorteo',
		allOf: ['draw.create'],
		video: 'sorteo',
		times: [2.25, 7.5, 15, 23],
		steps: [
			'En «Sorteos», elegir «Nuevo sorteo».',
			'Completar «Tipo», «Nombre» y «Fecha del sorteo».',
			'Definir el «Corte de pagos» y, en los mensuales, la «Cuota requerida». El final y el extraordinario por pago total exigen el bono pagado por completo.',
			'Elegir «Crear sorteo».'
		]
	},
	{
		id: 'padron',
		group: 'admin',
		title: 'Generar y congelar el padrón',
		anyOf: ['draw.generate_roster', 'draw.freeze_roster'],
		video: 'padron',
		times: [2.25, 7, 11.25, 18.5, 21.5],
		steps: [
			'En «Sorteos», abrir el sorteo.',
			'Elegir «Generar padrón».',
			'Revisar con «Ver padrón» quiénes están habilitados.',
			'Volver al sorteo, marcar «Confirmo que este padrón es el definitivo…» y, si lo pide, completar «Motivo para congelar».',
			'Elegir «Congelar padrón». No se puede deshacer.'
		]
	},
	{
		id: 'ganadores',
		group: 'admin',
		title: 'Cargar los ganadores',
		allOf: ['draw.load_winner'],
		video: 'ganadores',
		times: [2.25, 9, 16.75, 22.75, 26.5],
		steps: [
			'Con el padrón congelado, abrir el sorteo y elegir «Cargar ganadores».',
			'Si falta el premio, completar «Posición» y «Nombre del premio» y elegir «Crear premio».',
			'Escribir el «Número ganador» y elegir «Validar contra el padrón congelado».',
			'Elegir «Adjudicar el premio» o «Dejar sin adjudicar».',
			'Elegir «Ir a completar el sorteo» y después «Completar sorteo».'
		]
	},
	{
		id: 'cobrador-mis-bonos',
		group: 'collector',
		title: 'Ver mis bonos',
		allOf: ['bond.view_own'],
		video: 'cobrador-mis-bonos',
		times: [2.25, 4, 11.25],
		steps: [
			'Entrar en «Mi portal» y, si hay más de una campaña, elegirla.',
			'Abajo, tocar «Bonos».',
			'Tocar el número de un bono para ver el detalle.'
		]
	},
	{
		id: 'cobrador-vender',
		group: 'collector',
		title: 'Vender un bono',
		allOf: ['sale.create_own'],
		video: 'cobrador-vender',
		times: [5.75, 10.75, 21, 24],
		steps: [
			'En «Bonos», abrir el bono y elegir «Registrar venta».',
			'Elegir un comprador propio o «Crear comprador nuevo».',
			'Elegir la forma de pago y las fechas.',
			'Elegir «Enviar venta». La administración tiene que confirmarla.'
		]
	},
	{
		id: 'cobrador-cobrar',
		group: 'collector',
		title: 'Cobrar en efectivo',
		allOf: ['payment.create_own'],
		video: 'cobrador-cobrar',
		times: [4, 12.25, 15.5, 19],
		steps: [
			'En «Por cobrar», buscar la cuota; si vence más adelante, abrir la venta en «Ventas».',
			'Elegir «Cobrar».',
			'Revisar el importe, «Efectivo» y la fecha.',
			'Elegir «Enviar cobro de …».'
		]
	},
	{
		id: 'cobrador-transferencia',
		group: 'collector',
		title: 'Avisar una transferencia',
		allOf: ['payment.create_own', 'movement.claim_own'],
		video: 'cobrador-transferencia',
		times: [8.75, 14, 18],
		steps: [
			'En la cuota, elegir «Cobrar» y después «Transferencia».',
			'Escribir el «Número de operación», o la hora del comprobante.',
			'Elegir «Avisar transferencia de …».'
		]
	},
	{
		id: 'cobrador-rendir',
		group: 'collector',
		title: 'Ver qué hay que rendir',
		allOf: ['movement.view_own'],
		video: 'cobrador-rendir',
		times: [4, 7, 12, 17],
		steps: [
			'Abajo, tocar «A rendir».',
			'Revisar el «Efectivo en mi poder».',
			'Ver el estado de las «Transferencias avisadas».',
			'Entregar el efectivo en el cuartel.'
		]
	}
];

/** Tasks the holder of `permissions` can carry out, in work order, grouped by `group`. */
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
