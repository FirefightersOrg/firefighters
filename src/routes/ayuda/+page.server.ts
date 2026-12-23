/**
 * /ayuda (SAN-241): step by step help for the tasks the signed-in person can carry out. Any active
 * user may open it; the task list is filtered by permission.
 */
import { error } from '@sveltejs/kit';
import type { PageServerLoad } from './$types';
import { helpMedia, helpTasksFor } from '$lib/domain/help-tasks';
import { requireActiveUser } from '$lib/server/auth/guards';
import { permissionsUnavailable } from '$lib/server/auth/permissions';

/** The requested step (1-based), kept inside the task. */
function stepNumber(value: string | null, count: number): number {
	const step = Number(value ?? 1);
	return Number.isInteger(step) ? Math.min(Math.max(step, 1), count) : 1;
}

export const load: PageServerLoad = async ({ locals, url }) => {
	requireActiveUser(locals, url.pathname + url.search);
	if (permissionsUnavailable(locals.permissions)) {
		error(500, { message: 'No se pudo verificar el permiso. Volver a intentar.' });
	}

	const tasks = helpTasksFor(locals.permissions ?? []);
	const requested = tasks.findIndex((task) => task.id === url.searchParams.get('tarea'));
	const index = Math.max(requested, 0);
	const task = tasks[index];
	// Numbering, «Anterior» and «Siguiente» stay inside the group of the open task.
	const group = tasks.filter((other) => other.group === task?.group);

	return {
		tasks: tasks.map(({ id, group, title, steps }) => ({
			id,
			group,
			title,
			stepCount: steps.length
		})),
		index: group.indexOf(task),
		current: task
			? {
					id: task.id,
					group: task.group,
					title: task.title,
					steps: [...task.steps],
					times: [...task.times],
					step: stepNumber(url.searchParams.get('paso'), task.steps.length),
					...helpMedia(task.video, __TUTORIAL_FILES__)
				}
			: null
	};
};
