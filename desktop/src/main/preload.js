const { contextBridge, ipcRenderer } = require('electron');

contextBridge.exposeInMainWorld('spinDeck', {
  // Library
  getLibrary: () => ipcRenderer.invoke('library:get'),
  importFilesDialog: () => ipcRenderer.invoke('library:importFilesDialog'),
  importFolderDialog: () => ipcRenderer.invoke('library:importFolderDialog'),
  importPaths: (paths) => ipcRenderer.invoke('library:importPaths', paths),
  updateMetadata: (trackId, payload) => ipcRenderer.invoke('library:updateMetadata', trackId, payload),
  pickImageDialog: () => ipcRenderer.invoke('library:pickImageDialog'),
  deleteTrack: (trackId, deleteFile) => ipcRenderer.invoke('library:deleteTrack', trackId, deleteFile),
  revealInFolder: (filePath) => ipcRenderer.invoke('library:revealInFolder', filePath),
  toggleFavorite: (trackId) => ipcRenderer.invoke('library:toggleFavorite', trackId),
  createPlaylist: (name) => ipcRenderer.invoke('library:createPlaylist', name),
  deletePlaylist: (id) => ipcRenderer.invoke('library:deletePlaylist', id),
  addTrackToPlaylist: (playlistId, trackId) => ipcRenderer.invoke('library:addTrackToPlaylist', playlistId, trackId),
  removeTrackFromPlaylist: (playlistId, trackId) => ipcRenderer.invoke('library:removeTrackFromPlaylist', playlistId, trackId),
  getStorageStats: () => ipcRenderer.invoke('library:storageStats'),
  clearCache: () => ipcRenderer.invoke('library:clearCache'),

  // Downloader
  smartSearch: (query) => ipcRenderer.invoke('downloader:search', query),
  downloadAlbumaty: (item) => ipcRenderer.invoke('downloader:downloadAlbumaty', item),
  downloadOfficial: (track, rawQuery) => ipcRenderer.invoke('downloader:downloadOfficial', track, rawQuery),
  downloadUrl: (url) => ipcRenderer.invoke('downloader:downloadUrl', url),
  onDownloadProgress: (cb) => {
    const handler = (_, payload) => cb(payload);
    ipcRenderer.on('downloader:progress', handler);
    return () => ipcRenderer.removeListener('downloader:progress', handler);
  },

  // Window controls
  openMusicFolder: () => ipcRenderer.invoke('app:openMusicFolder'),
  getVersion: () => ipcRenderer.invoke('app:getVersion')
});
