import { describe, expect, it } from 'vitest';
import { render } from 'svelte/server';
import Page from './+page.svelte';

const tasks = [
	{ id: 'crear-campana', group: 'admin', title: 'Crear una campaña', stepCount: 2 },
	{ id: 'venta', group: 'admin', title: 'Registrar una venta', stepCount: 2 }
];
const current = {
	id: 'crear-campana',
	group: 'admin',
	title: 'Crear una campaña',
	steps: ['Primer paso.', 'Segundo paso.'],
	times: [1, 5],
	step: 1,
	video: null as string | null,
	poster: null as string | null
};
const page = (patch: Partial<typeof current> | null = {}, index = 0) =>
	render(Page, {
		props: {
			data: { tasks, index, current: patch && { ...current, ...patch } }
		} as never
	}).body.replace(/<!--.*?-->/g, '');

describe('/ayuda', () => {
	it('says the video is coming instead of showing a player without a file', () => {
		const body = page();
		expect(body).not.toContain('<video');
		expect(body).toContain('Video próximamente');
		expect(body).toContain('Primer paso.');
	});

	it('plays nothing and downloads nothing until asked', () => {
		const body = page({ video: '/tutorial/crear-campana.mp4', poster: '/tutorial/x.jpg' });
		const video = body.match(/<video[^>]*>/)![0];
		expect(video).toContain('preload="none"');
		expect(video).toContain('controls');
		expect(video).toContain('playsinline');
		expect(video).toContain('poster="/tutorial/x.jpg"');
		expect(video).not.toContain('autoplay');
		expect(body).not.toContain('Video próximamente');
	});

	it('turns the steps into chapters of the video', () => {
		const body = page({ video: '/tutorial/crear-campana.mp4' });
		expect(body).toMatch(/href="\/ayuda\?tarea=crear-campana" aria-current="page"/);
		expect(body).toMatch(/href="\/ayuda\?tarea=crear-campana" [^>]*aria-current="step"/);
		expect(body).toContain('href="/ayuda?tarea=crear-campana&amp;paso=2"');
		expect(body).toContain('Tocar un paso para verlo en el video.');
	});

	it('shows plain steps when there is no video to move', () => {
		const body = page();
		expect(body).not.toContain('paso=2');
		expect(body).not.toContain('aria-current="step"');
		expect(body).toContain('Segundo paso.');
	});

	it('walks between tasks', () => {
		const first = page();
		expect(first).toContain('Siguiente tarea');
		expect(first).toContain('href="/ayuda?tarea=venta"');
		expect(first).not.toContain('Tarea anterior');
		const last = page({ id: 'venta' }, 1);
		expect(last).toContain('Tarea anterior');
		expect(last).not.toContain('Siguiente tarea');
	});

	it('keeps the two groups apart and sizes the phone videos as portrait', () => {
		const body = render(Page, {
			props: {
				data: {
					tasks: [
						...tasks,
						{ id: 'cobrador-mis-bonos', group: 'collector', title: 'Ver mis bonos', stepCount: 2 }
					],
					index: 0,
					current: {
						...current,
						id: 'cobrador-mis-bonos',
						group: 'collector',
						video: '/tutorial/cobrador-mis-bonos.mp4'
					}
				}
			} as never
		}).body;
		expect(body).toContain('Administración');
		expect(body).toContain('Portal del cobrador');
		expect(body).toContain('aspect-[390/844]');
		expect(body).toContain('Tarea 1 de 1');
		expect(body).not.toContain('Tarea anterior');
	});

	it('has an empty state for someone with no task', () => {
		expect(page(null)).toContain('Todavía no hay tareas de ayuda');
	});
});
