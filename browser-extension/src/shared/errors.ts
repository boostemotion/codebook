export class CipherbookError extends Error {
  constructor(
    readonly code: string,
    message: string,
    readonly status?: number,
  ) {
    super(message);
    this.name = "CipherbookError";
  }
}

export function errorMessage(error: unknown): string {
  if (error instanceof CipherbookError || error instanceof Error) {
    return error.message;
  }
  return "操作失败，请稍后重试。";
}

export function errorCode(error: unknown): string {
  return error instanceof CipherbookError ? error.code : "unknown";
}
