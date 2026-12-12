export interface AddressProgress {
  id: string;
  label: string;
  network: string;
  status: string;
  completeness: string;
  stale: boolean;
  workActive: boolean;
  providerHistoryAvailable: boolean;
  oldest: string | null;
  lastSuccessfulSync: string | null;
}

export const addressNotice = (address: AddressProgress) => {
  const { label, status, workActive, completeness } = address;
  if (status === 'error') return `The last refresh failed for ${label}.`;
  if (!address.providerHistoryAvailable || status === 'unavailable') {
    return `The history provider for ${label} is unavailable.`;
  }
  if (completeness === 'partial') {
    return workActive
      ? `History for ${label} is partial. A sync is in progress or queued.`
      : `History for ${label} is partial. No sync is currently queued.`;
  }
  if (completeness === 'syncing') {
    return workActive
      ? `Waiting for the first history import for ${label}.`
      : `No history has been imported for ${label} yet.`;
  }
  if (address.stale) return `The last successful check for ${label} is out of date.`;
  return null;
};
