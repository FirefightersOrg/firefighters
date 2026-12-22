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
