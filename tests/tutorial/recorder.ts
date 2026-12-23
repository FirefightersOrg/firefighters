import { execFileSync } from 'node:child_process';
import { mkdirSync } from 'node:fs';
import type { Browser, Locator, Page } from '@playwright/test';
import { login } from '../e2e/helpers';
import { USERS, type TutorialRole } from './data';
import { installOverlay } from './overlay';

export const VIEWPORT = { width: 1280, height: 720 };
/** A phone, for the videos of the collector portal. */
export const MOBILE_VIEWPORT = { width: 390, height: 844 };
/** Versioned with the app and served from there; the service worker does not precache it. */
const OUTPUT_DIR = 'static/tutorial';
const RAW_DIR = 'test-results/tutorial-raw';

const ffmpeg = (...args: string[]) =>
	execFileSync(process.env.FFMPEG ?? 'ffmpeg', ['-y', '-loglevel', 'error', ...args], {
		stdio: 'inherit'
	});

/** Playwright records WebM; iOS Safari needs H.264 MP4. No audio, playable while downloading. */
function toMp4(source: string, target: string) {
	ffmpeg(
		...['-i', source, '-an'],
		...['-c:v', 'libx264', '-preset', 'slow', '-crf', '26', '-pix_fmt', 'yuv420p'],
		...['-movflags', '+faststart', target]
	);
}

/** The poster is the end of the video: the screen the steps lead to. */
function toPoster(video: string, target: string) {
	ffmpeg('-sseof', '-0.5', '-i', video, '-frames:v', '1', '-q:v', '4', '-update', '1', target);
}

/** The actions of a script, at a pace a person can follow. */
export class Tutorial {
	readonly page: Page;

	constructor(page: Page) {
		this.page = page;
	}

	pause(ms = 800) {
		return this.page.waitForTimeout(ms);
	}

	/** Shows the on-screen text (the videos have no voice) and leaves time to read it. */
	async caption(text: string) {
		await this.page.evaluate(
			(detail) => dispatchEvent(new CustomEvent('tutorial-caption', { detail })),
			text
		);
		await this.pause(700 + text.length * 30);
	}

	/** Scrolls the target to the middle of the screen and moves the cursor onto it. */
	async point(target: Locator) {
		await target.waitFor();
		await target.evaluate((el) => el.scrollIntoView({ block: 'center', behavior: 'smooth' }));
		await this.pause(400);
		await this.page.evaluate(() => dispatchEvent(new Event('tutorial-raise')));
		const box = await target.boundingBox();
		if (!box) throw new Error('tutorial: the target is not visible');
		await this.page.mouse.move(box.x + Math.min(box.width / 2, 160), box.y + box.height / 2, {
			steps: 20
		});
		await this.pause(150);
	}

	async click(target: Locator) {
		await this.point(target);
		await this.page.mouse.down();
		await this.pause(100);
		await this.page.mouse.up();
		await this.pause(300);
	}

	async type(target: Locator, value: string) {
		await this.click(target);
		// A default that is already right is only pointed at: retyping it flashes validation errors.
		if ((await target.inputValue()) === value) return this.pause(400);
		await target.fill('');
		await target.pressSequentially(value, { delay: 50 });
		await this.pause(300);
	}

	/** For controls that are not typed key by key (dates, selects). */
	async set(target: Locator, value: string) {
		await this.point(target);
		if ((await target.evaluate((el) => el.tagName)) === 'SELECT') await target.selectOption(value);
		else await target.fill(value);
		await this.pause(400);
	}
}

/**
 * Records `script` as `static/tutorial/<slug>.mp4`, with its poster `<slug>.jpg`, signed in as
 * `role`. The sign-in happens in a context without video, so no credentials appear. The files are
 * written only when the script ends.
 */
export async function record(
	browser: Browser,
	{
		slug,
		title,
		role,
		viewport = VIEWPORT
	}: { slug: string; title: string; role: TutorialRole; viewport?: typeof VIEWPORT },
	script: (t: Tutorial) => Promise<void>
) {
	const signIn = await browser.newContext();
	await login(await signIn.newPage(), USERS[role]);
	const storageState = await signIn.storageState();
	await signIn.close();

	const context = await browser.newContext({
		storageState,
		viewport,
		recordVideo: { dir: RAW_DIR, size: viewport }
	});
	try {
		await context.addInitScript(installOverlay);
		const page = await context.newPage();
		const video = page.video()!;
		await page.setContent(
			`<body style="margin:0;height:100vh;display:grid;place-items:center;background:#111827;color:#fff;text-align:center;font:600 min(48px,7vw) system-ui,sans-serif">${title}</body>`
		);
		await page.waitForTimeout(1500);
		await script(new Tutorial(page));
		await context.close(); // finishes the video file
		await video.saveAs(`${RAW_DIR}/${slug}.webm`);
		mkdirSync(OUTPUT_DIR, { recursive: true });
		toMp4(`${RAW_DIR}/${slug}.webm`, `${OUTPUT_DIR}/${slug}.mp4`);
		toPoster(`${OUTPUT_DIR}/${slug}.mp4`, `${OUTPUT_DIR}/${slug}.jpg`);
	} finally {
		await context.close();
	}
}
