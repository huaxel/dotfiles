/**
 * Recent provider failures observed outside the router.
 *
 * Pi only asks the router to switch after an error when auto-retry is enabled.
 * Recording switch-worthy assistant errors lets the next user turn avoid the
 * failed provider even when retries are off, at the cost of one cache miss.
 * Failures are kept in memory for a bounded cooldown and cleared on success.
 */
import { candidateKey, failureWarrantsSwitch, type PolicyCandidate } from "./policy.ts";

export const DEFAULT_FAILURE_COOLDOWN_MS = 5 * 60_000;

interface FailureTrackerOptions {
	cooldownMs?: number;
	now?: () => number;
}

export class FailureTracker {
	private readonly cooldownMs: number;
	private readonly now: () => number;
	private readonly failures = new Map<string, number>();

	constructor(options: FailureTrackerOptions = {}) {
		this.cooldownMs = options.cooldownMs ?? DEFAULT_FAILURE_COOLDOWN_MS;
		this.now = options.now ?? Date.now;
	}

	/** Remember a switch-worthy error for this candidate; ordinary errors are ignored. */
	record(candidate: PolicyCandidate, errorMessage: string | undefined): void {
		if (!failureWarrantsSwitch(errorMessage)) return;
		this.failures.set(candidateKey(candidate), this.now());
	}

	/** A successful response makes the candidate eligible for selection again. */
	clear(candidate: PolicyCandidate): void {
		this.failures.delete(candidateKey(candidate));
	}

	/** Whether the candidate failed within the cooldown window. */
	isRecent(candidate: PolicyCandidate): boolean {
		const key = candidateKey(candidate);
		const failedAt = this.failures.get(key);
		if (failedAt === undefined) return false;
		if (this.now() - failedAt >= this.cooldownMs) {
			this.failures.delete(key);
			return false;
		}
		return true;
	}
}
