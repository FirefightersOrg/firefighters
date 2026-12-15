/**
 * `fetch` for test clients that retries a gateway failure (502/503/504) a few times.
 *
 * The local stack is Kong in front of PostgREST. Kong can reuse a keep-alive connection that
 * PostgREST already closed and answer 502 ("upstream prematurely closed connection") for a
 * request PostgREST never saw; the app then turns it into a 500. That is the stack, not an answer
 * of the code under test, so a client that opts in retries it. Application errors (4xx, and the
 * 500s PostgREST itself returns for a raised exception) are never retried.
 */
const GATEWAY_FAILURES = new Set([502, 503, 504]);

export async function retryingFetch(
	input: RequestInfo | URL,
	init?: RequestInit
): Promise<Response> {
	let response = await fetch(input, init);
	for (let attempt = 1; attempt <= 3 && GATEWAY_FAILURES.has(response.status); attempt++) {
		await new Promise((resolve) => setTimeout(resolve, 200 * attempt));
		response = await fetch(input, init);
	}
	return response;
}
