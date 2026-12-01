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

export function saveChoice(user: string, campaign: string, choice: Choices): void {
	if (!user || !campaign) return;
	try {
		const existing = JSON.parse(localStorage.getItem(key(user, campaign)) ?? '{}');
		const collectorId = choice.collectorId ?? existing.collectorId;
		const paymentMethod = choice.paymentMethod ?? existing.paymentMethod;
		localStorage.setItem(
			key(user, campaign),
			JSON.stringify({
				...(typeof collectorId === 'string' && collectorId ? { collectorId } : {}),
				...(['cash', 'transfer'].includes(paymentMethod) ? { paymentMethod } : {})
			})
		);
	} catch {
		/* Storage is optional. */
	}
}

export function clearChoices(user: string): void {
	if (!user) return;
	try {
		const userPrefix = `${prefix}${user}:`;
		for (let i = localStorage.length - 1; i >= 0; i--) {
			const item = localStorage.key(i);
			if (item?.startsWith(userPrefix)) localStorage.removeItem(item);
		}
	} catch {
		/* Storage is optional. */
	}
}
