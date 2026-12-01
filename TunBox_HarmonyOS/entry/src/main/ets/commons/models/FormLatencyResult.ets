export enum FormLatencyStatus {
  TESTING = 'testing',
  MEASURED = 'measured',
  TIMEOUT = 'timeout',
  UNAVAILABLE = 'unavailable'
}

/** Per-card data sent separately from the connection snapshot. */
export class FormLatencyResult {
  readonly nodeName: string;
  readonly stateCode: string;
  proxyChainEntry: string = '';
  readonly requestedAt: number = Date.now();
  status: FormLatencyStatus = FormLatencyStatus.TESTING;
  delayMs: number = 0;

  constructor(nodeName: string, stateCode: string) {
    this.nodeName = nodeName;
    this.stateCode = stateCode;
  }
}
