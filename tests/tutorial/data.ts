import { baDay } from '../e2e/helpers';

/**
 * Every name, amount and number the tutorials use. All invented. The recorded journey is the shared
 * seed: each script continues from what the previous one left, so changing a value here changes
 * what every later video shows. Dates are relative to the recording day.
 */
export const INSTITUTION = 'Bomberos Voluntarios';

const PASSWORD = 'Tutorial123456!';
const user = (role: string, email: string, fullName: string) => ({
	email: `${email}@tutorial.local`,
	password: PASSWORD,
	fullName,
	roleNames: [role]
});

/** One user per role (the role names of the `roles` table). */
export const USERS = {
	admin: user('admin', 'administracion', 'Marta Quiroga'),
	operator: user('operator', 'operaciones', 'Julián Ferreyra'),
	treasurer: user('treasurer', 'tesoreria', 'Silvia Ledesma'),
	collector: user('collector', 'cobranzas', 'Ramiro Ojeda'),
	readOnly: user('read-only', 'consulta', 'Elena Paz')
};
export type TutorialRole = keyof typeof USERS;

export const CAMPAIGN = {
	name: 'Bono Solidario de ejemplo',
	startsOn: () => baDay(0),
	endsOn: () => baDay(120),
	simpleBondValue: '12000',
	installmentCount: '4',
	numberDigits: '4',
	maxNumber: '9999',
	associatedNumberOffset: '4871',
	barcodeMode: 'base_number'
};

/** Simple bonds loaded by hand, by base number. */
export const BONDS = ['101', '102', '103', '104', '105'];

/** The first one signs in with the `collector` user, for the videos of their portal. */
export const COLLECTORS = [
	{
		name: USERS.collector.fullName,
		phone: '11 5555-0101',
		user: `${USERS.collector.fullName} (${USERS.collector.email})`
	},
	{ name: 'Norma Vidal', phone: '11 5555-0102', user: null }
];

/** The first delivery: a range of BONDS for the first collector. The rest stay available. */
export const DELIVERY = { from: BONDS[0], to: BONDS[2], count: 3 };

/** The buyer of the sale the admin registers: bond DELIVERY.from, in installments. */
export const BUYER = { firstName: 'Lucía', lastName: 'Benítez', phone: '11 5555-0201' };
export const SOLD_BOND = DELIVERY.from;

/** The transfer loaded by hand: the second installment of SOLD_BOND. */
export const TRANSFER = { amount: '3000', operationNumber: '00012345', concept: 'Pago de la rifa' };

export const DRAW = {
	name: 'Sorteo mensual de ejemplo',
	date: () => baDay(1),
	/** Today's payments still count. */
	cutoff: () => `${baDay(0)}T23:59`,
	requiredInstallment: '1',
	prize: 'Bicicleta'
};

/** The buyer of the sale the collector sends from the portal: the bond after SOLD_BOND. */
export const PORTAL_BUYER = { firstName: 'Diego', lastName: 'Sosa', phone: '11 5555-0202' };
export const PORTAL_BOND = BONDS[1];
export const PORTAL_TRANSFER_OPERATION = '00067890';
