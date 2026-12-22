import type { ExternalSourceId } from './types';
import { createMercadoPagoSource, type MercadoPagoSourceConfig } from './mercadopago/source';

/**
 * id -> factory. Adding a provider = one new folder implementing `MovementSource` plus one line here
 * (and its config type in `SourceConfigs`). Configuration (tokens, secrets, accounts) is always passed
 * in by the caller; sources never read the environment.
 */
export interface SourceConfigs {
	mercadopago: MercadoPagoSourceConfig;
}

type Factories = { mercadopago: typeof createMercadoPagoSource };

export const movementSourceFactories: Factories = {
	mercadopago: createMercadoPagoSource
};

export function isRegisteredSource(id: string): id is keyof SourceConfigs {
	return Object.hasOwn(movementSourceFactories, id);
}

export function createMovementSource<K extends keyof SourceConfigs>(
	id: K,
	config: SourceConfigs[K]
): ReturnType<Factories[K]> {
	if (!isRegisteredSource(id)) throw new Error(`Unknown movement source: ${String(id)}`);
	return movementSourceFactories[id](config) as ReturnType<Factories[K]>;
}

/** Ids that are valid in the DB enum but have no Strategy yet. */
export const PENDING_SOURCES: readonly ExternalSourceId[] = ['bank_statement', 'email'];
