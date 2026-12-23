import { expect } from '@playwright/test';
import { open } from '../e2e/helpers';
import { CAMPAIGN } from './data';
import type { Tutorial } from './recorder';

/** A bond number as the app prints it. */
export const padded = (number: string) => number.padStart(Number(CAMPAIGN.numberDigits), '0');

/** Where the collector's videos start: with one campaign, «Mi portal» opens «Por cobrar». */
export async function openPortal(t: Tutorial) {
	await open(t.page, '/portal');
	await expect(t.page).toHaveURL(/\/por-cobrar$/);
	await t.caption('Al entrar al portal se ve «Por cobrar».');
}

/** A section of the portal, from the bar at the bottom of the phone. */
export async function openTab(t: Tutorial, name: string, url: RegExp) {
	await t.click(t.page.locator('[data-portal-tabs]').getByRole('link', { name }));
	await expect(t.page).toHaveURL(url);
	await t.page.waitForLoadState('networkidle');
}
