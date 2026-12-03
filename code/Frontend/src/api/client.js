// Shared frontend api utility file, backend requests kept here, calls helper methods instead of raw fetches, handles request setup automatically
import { clearSession, getToken } from '../auth/session';

const API_BASE = import.meta.env.VITE_API_URL || '/api';

async function request(path, { method = 'GET', body, headers } = {}) {
  const url = `${API_BASE}${path}`;
  console.log(`[API] ${method} ${url}`); // Debug logging

  const isFormData = typeof FormData !== 'undefined' && body instanceof FormData;
  const res = await fetch(url, {
    method,
    headers: {
      ...(isFormData ? {} : { 'Content-Type': 'application/json' }),
      ...(getToken() ? { Authorization: `Bearer ${getToken()}` } : {}),
      ...headers,
    },
    body: body ? (isFormData ? body : JSON.stringify(body)) : undefined,
    credentials: 'include',
  });

  if (!res.ok) {
    // A 401 on a request that carried a login token means that login is over
    // (expired, or the account was reset or changed). Clearing the session sends
    // the user to the login page instead of leaving them on broken screens.
    if (res.status === 401 && getToken()) clearSession();
    const text = await res.text().catch(() => '');
    console.error(`[API Error] ${method} ${url} - ${res.status}:`, text);
    const err = new Error(text || `HTTP ${res.status}`);
    err.status = res.status;
    err.url = url;
    throw err;
  }

  const ct = res.headers.get('content-type') || '';
  return ct.includes('application/json') ? res.json() : res.text();
}

export const api = {
  // Health check
  health: () => request('/health'),

  // Auth APIs
  login: (email, password) =>
    request('/auth/login', { method: 'POST', body: { email, password } }),

  // handles request access
  requestAccess: (name, email) =>
    request('/access-requests', { method: 'POST', body: { name, email } }),

  // handles setup password
  setupPassword: (token, password) =>
    request('/auth/setup-password', { method: 'POST', body: { token, password } }),

  // Admin access-request APIs (the server rejects non-admins)
  listAccessRequests: () => request('/admin/requests'),

  // handles approve access request
  approveAccessRequest: (id, role) =>
    request(`/admin/requests/${encodeURIComponent(id)}/approve`, { method: 'POST', body: { role } }),

  // handles deny access request
  denyAccessRequest: (id) =>
    request(`/admin/requests/${encodeURIComponent(id)}/deny`, { method: 'POST' }),

  // Admin user APIs
  listUsers: () => request('/admin/users'),

  // handles reset user password: returns a new one-time setup link
  resetUserPassword: (id) =>
    request(`/admin/users/${encodeURIComponent(id)}/reset-password`, { method: 'POST' }),

  // Current user info
  getCurrentUser: () => request('/user'),

  // Document APIs
  listDocuments: () => request('/document'),
  
  // handles search documents
  searchDocuments: (params = {}) => {
    const qs = Object.entries(params)
      .filter(([, v]) => v != null && String(v).trim() !== '')
      .map(([k, v]) => `${encodeURIComponent(k)}=${encodeURIComponent(v)}`)
      .join('&');
    const path = qs ? `/document?${qs}` : '/document';
    return request(path);
  },
  
  // handles get document
  getDocument: async (id) => {
    const res = await request(`/document?id=${encodeURIComponent(id)}`);
    return Array.isArray(res) ? res[0] : res;
  },
  
  // handles create document
  createDocument: (payload) =>
    request('/document', { method: 'POST', body: payload }),
  
  // handles update document
  updateDocument: (id, payload, params = {}) => {
    const searchParams = new URLSearchParams();
    searchParams.set('id', id);
    
    // Add optional parameters like change_note and created_by
    Object.entries(params).forEach(([key, value]) => {
      if (value !== undefined && value !== null && String(value).trim() !== '') {
        searchParams.set(key, value);
      }
    });
    
    return request(`/document?${searchParams.toString()}`, { 
      method: 'PUT', 
      body: payload 
    });
  },
  
  // handles delete document
  deleteDocument: (id) =>
    request(`/document?id=${encodeURIComponent(id)}`, { method: 'DELETE' }),

  // Artifact APIs
  uploadArtifact: (file) => {
    const form = new FormData();
    form.append('file', file);
    return request('/artifact', { method: 'POST', body: form }).catch((err) => {
      if (err?.status === 404) {
        return request('/artifacts', { method: 'POST', body: form });
      }
      throw err;
    });
  },

  // handles delete artifact
  deleteArtifact: (id) =>
    request(`/artifact?id=${encodeURIComponent(id)}`, { method: 'DELETE' }).catch((err) => {
      if (err?.status === 404) {
        return request(`/artifacts?id=${encodeURIComponent(id)}`, { method: 'DELETE' });
      }
      throw err;
    }),

  // Document version APIs
  listDocumentVersions: (id) =>
    request(`/document/versions?id=${encodeURIComponent(id)}`),
  
  // handles get document version
  getDocumentVersion: (id, versionNumber) =>
    request(`/document/version?id=${encodeURIComponent(id)}&version=${encodeURIComponent(versionNumber)}`),
  
  // handles restore document version
  restoreDocumentVersion: (id, versionNumber) =>
    request(`/document/restore?id=${encodeURIComponent(id)}&version=${encodeURIComponent(versionNumber)}`, { 
      method: 'POST' 
    }),

  // Document partial data APIs
  getDocumentMedications: (id) =>
    request(`/document/medications?id=${encodeURIComponent(id)}`),
  
  // handles get document vitals
  getDocumentVitals: (id) =>
    request(`/document/vitals?id=${encodeURIComponent(id)}`),

  // Script Request APIs
  listScriptRequests: (params = {}) => {
    const qs = Object.entries(params)
      .filter(([, v]) => v != null && String(v).trim() !== '')
      .map(([k, v]) => `${encodeURIComponent(k)}=${encodeURIComponent(v)}`)
      .join('&');
    const path = qs ? `/script-request?${qs}` : '/script-request';
    return request(path);
  },
  
  // handles get script request
  getScriptRequest: async (id) => {
    const res = await request(`/script-request?id=${encodeURIComponent(id)}`);
    return Array.isArray(res) ? res[0] : res;
  },
  
  // handles create script request
  createScriptRequest: (payload) =>
    request('/script-request', { method: 'POST', body: payload }),
  
  // handles update script request
  updateScriptRequest: (id, payload) =>
    request(`/script-request?id=${encodeURIComponent(id)}`, { 
      method: 'PUT', 
      body: payload 
    }),
  
  // handles delete script request
  deleteScriptRequest: (id) =>
    request(`/script-request?id=${encodeURIComponent(id)}`, { 
      method: 'DELETE' 
    }),
};

// Export for debugging
if (import.meta.env.DEV) {
  console.log('[API Client] Base URL:', API_BASE);
  console.log('[API Client] Token present:', !!getToken());
}
