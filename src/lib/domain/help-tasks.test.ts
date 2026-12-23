import { describe, expect, it } from 'vitest';
import { PERMISSIONS } from '$lib/server/auth/permission-codes';
import { mainNavItems } from '$lib/navigation';
import { HELP_TASKS, helpMedia, helpTasksFor } from './help-tasks';

const ids = (permissions: readonly string[]) => helpTasksFor(permissions).map((task) => task.id);
const nav = (permissions: readonly string[]) =>
	mainNavItems(permissions, '/ayuda').map((item) => item.label);

describe('help tasks', () => {
	it('lists the office tasks and then the collector ones, in work order', () => {
		expect(ids(PERMISSIONS)).toEqual([
			'crear-campana',
			'activar-campana',
			'cargar-bonos',
			'cobradores',
			'entregar-bonos',
			'venta',
			'pagos',
			'rendicion',
			'transferencia',
			'sorteo',
			'padron',
			'ganadores',
			'cobrador-mis-bonos',
			'cobrador-vender',
			'cobrador-cobrar',
			'cobrador-transferencia',
			'cobrador-rendir'
		]);
	});

	it('has three to five steps and a permission per task', () => {
		for (const task of HELP_TASKS) {
			expect(task.steps.length, task.id).toBeGreaterThanOrEqual(3);
			expect(task.steps.length, task.id).toBeLessThanOrEqual(5);
			expect([...(task.anyOf ?? []), ...(task.allOf ?? [])].length, task.id).toBeGreaterThan(0);
		}
	});

	it('requires every code of allOf and one of anyOf', () => {
		expect(ids(['payment.create'])).toEqual([]);
		expect(ids(['payment.create', 'settlement.update_open'])).toEqual(['pagos']);
		expect(ids(['draw.freeze_roster'])).toEqual(['padron']);
	});

	it('gives a collector only the portal tasks, and the navigation entry', () => {
		const collector = [
			'campaign.view',
			'bond.view_own',
			'sale.create_own',
			'payment.create_own',
			'movement.claim_own',
			'movement.view_own'
		];
		expect(helpTasksFor(collector).map((task) => task.group)).toEqual(Array(5).fill('collector'));
		expect(nav(collector)).toContain('Ayuda');
		expect(nav(['campaign.view'])).not.toContain('Ayuda');
	});

	it('points to a video and poster only when the files exist', () => {
		expect(helpMedia('venta', [])).toEqual({ video: null, poster: null });
		expect(helpMedia('venta', ['venta.jpg'])).toEqual({ video: null, poster: null });
		expect(helpMedia('venta', ['venta.mp4'])).toEqual({
			video: '/tutorial/venta.mp4',
			poster: null
		});
		expect(helpMedia('venta', ['venta.mp4', 'venta.jpg']).poster).toBe('/tutorial/venta.jpg');
	});
});

describe('help task chapters', () => {
	it('has one start per step, in order', () => {
		for (const task of HELP_TASKS) {
			expect(task.times, task.id).toHaveLength(task.steps.length);
			expect(
				[...task.times].sort((a, b) => a - b),
				task.id
			).toEqual([...task.times]);
		}
	});
});
