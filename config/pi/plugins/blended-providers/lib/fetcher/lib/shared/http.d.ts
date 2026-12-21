export declare function readTextLimited(response: Response, maxBytes?: number): Promise<string>;
export declare function fetchJson(url: string, init?: RequestInit, timeoutMs?: number, fetchImpl?: typeof fetch): Promise<{
    response: Response;
    data: any;
}>;
