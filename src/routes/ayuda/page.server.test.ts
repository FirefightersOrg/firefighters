import { describe, expect, it } from 'vitest';
import { PERMISSIONS } from '$lib/server/auth/permission-codes';
import { load } from './+page.server';

const run = (query = '', permissions: readonly string[] | null = PERMISSIONS, signedIn = true) =>
	load({
		url: new URL(`http://localhost/ayuda${query}`),
		locals: {
			user: signedIn ? { id: 'u' } : null,
			profile: signedIn ? { id: 'p' } : null,
			permissions
		}
	} as unknown as Parameters<typeof load>[0]) as Promise<{
		tasks: { id: string }[];
		index: number;
		current: { id: string; step: number } | null;
	}>;

describe('/ayuda load', () => {
	it('sends an anonymous visitor to login, keeping the task', async () => {
		await expect(run('?tarea=venta', [], false)).rejects.toMatchObject({
			status: 303,
			location: '/login?redirectTo=%2Fayuda%3Ftarea%3Dventa'
		});
	});

	it('answers 500 when permissions could not be loaded', async () => {
		await expect(run('', null)).rejects.toMatchObject({ status: 500 });
	});

	it('opens the first task, or the requested one at the requested step', async () => {
		expect((await run()).current).toMatchObject({ id: 'crear-campana', step: 1 });
		const data = await run('?tarea=venta&paso=3');
		expect(data.current).toMatchObject({ id: 'venta', step: 3 });
		expect(data.tasks[data.index].id).toBe('venta'); // first group: same position
	});

	it('keeps the step inside the task', async () => {
		expect((await run('?paso=99')).current?.step).toBe(4);
		expect((await run('?paso=-1')).current?.step).toBe(1);
		expect((await run('?paso=abc')).current?.step).toBe(1);
	});

	it('counts inside the group of the open task', async () => {
		const data = await run('?tarea=cobrador-vender');
		expect(data.index).toBe(1);
		expect(data.current?.id).toBe('cobrador-vender');
	});

	it('only offers the tasks of the permissions, even when another is asked for', async () => {
		const data = await run('?tarea=crear-campana', ['sale.create']);
		expect(data.tasks.map((task) => task.id)).toEqual(['venta']);
		expect(data.current?.id).toBe('venta');
		expect((await run('', ['campaign.view'])).current).toBeNull();
	});
});
