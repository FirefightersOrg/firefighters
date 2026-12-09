/** Browser-only preferences. Storage may be blocked or unavailable. */
const prefix = 'firefighters:choices:';
type Choices = { collectorId?: string; paymentMethod?: 'cash' | 'transfer' };
const key = (user: string, campaign: string) => `${prefix}${user}:${campaign}`;

export function readChoices(
	user: string,
	campaign: string,
	activeCollectors: string[] = []
): Choices {
	try {
		const value = JSON.parse(localStorage.getItem(key(user, campaign)) ?? '{}');
		return {
			...(typeof value.collectorId === 'string' && activeCollectors.includes(value.collectorId)
				? { collectorId: value.collectorId }
				: {}),
			...(['cash', 'transfer'].includes(value.paymentMethod)
				? { paymentMethod: value.paymentMethod }
				: {})
		};
	} catch {
		return {};
	}
}

/**
 * Remembers what was just submitted successfully. An empty value never overwrites the remembered
 * one (an empty select is not a choice), and a corrupt stored value is replaced.
 */
export function saveChoice(user: string, campaign: string, choice: Choices): void {
	if (!user || !campaign) return;
	try {
		let existing: Record<string, unknown> = {};
		try {
			const parsed: unknown = JSON.parse(localStorage.getItem(key(user, campaign)) ?? '{}');
			if (parsed && typeof parsed === 'object') existing = parsed as Record<string, unknown>;
		} catch {
			/* Corrupt value: start over. */
		}
		const collectorId = choice.collectorId || existing.collectorId;
		const paymentMethod = choice.paymentMethod || existing.paymentMethod;
		localStorage.setItem(
			key(user, campaign),
			JSON.stringify({
				...(typeof collectorId === 'string' && collectorId ? { collectorId } : {}),
				...(paymentMethod === 'cash' || paymentMethod === 'transfer' ? { paymentMethod } : {})
			})
		);
	} catch {
		/* Storage is optional. */
	}
}

/**
 * Forgets the remembered choices of one user, or of every user when `user` is null. Signed out
 * without the logout form (expired session, another tab), the device has no known user, so every
 * user's choices go: they are only ids.
 */
export function clearChoices(user: string | null): void {
	if (user === '') return;
	try {
		const scope = user === null ? prefix : `${prefix}${user}:`;
		for (let i = localStorage.length - 1; i >= 0; i--) {
			const item = localStorage.key(i);
			if (item?.startsWith(scope)) localStorage.removeItem(item);
		}
	} catch {
		/* Storage is optional. */
	}
}
