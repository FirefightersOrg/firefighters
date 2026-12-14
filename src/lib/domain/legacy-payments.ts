/** SAN-218: one open campaign in the legacy-payments reconciliation (movement_legacy_reconcile). */
export interface LegacyCampaignRow {
	campaignId: string;
	campaignName: string;
	confirmedPayments: number;
	confirmedAmount: number;
	appliedAmount: number;
	withoutMovement: number;
	mismatched: number;
	pendingInSettlement: number;
	collectorDrafts: number;
	ok: boolean;
}
