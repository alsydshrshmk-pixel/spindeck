const { app, BrowserWindow, ipcMain, dialog, shell } = require('electron');
const path = require('path');
const { LibraryStore } = require('./library');
const downloader = require('./downloader');

let mainWindow = null;
let libraryStore = null;

function createWindow() {
  mainWindow = new BrowserWindow({
    width: 1320,
    height: 860,
    minWidth: 1020,
    minHeight: 680,
    backgroundColor: '#09090d',
    title: 'SpinDeck',
    icon: path.join(__dirname, '../../assets/icon.png'),
    autoHideMenuBar: true,
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      webSecurity: false // allows direct file:// audio & artwork loading inside desktop app
    }
  });

  mainWindow.loadFile(path.join(__dirname, '../renderer/index.html'));
}

function sendProgress(payload) {
  if (mainWindow && !mainWindow.isDestroyed()) {
    mainWindow.webContents.send('downloader:progress', payload);
  }
}

app.whenReady().then(() => {
  const userDataPath = app.getPath('userData');
  const musicDir = path.join(app.getPath('music'), 'SpinDeck');
  libraryStore = new LibraryStore(userDataPath, musicDir);

  createWindow();

  // Library IPC
  ipcMain.handle('library:get', () => libraryStore.getAll());

  ipcMain.handle('library:importFilesDialog', async () => {
    const res = await dialog.showOpenDialog(mainWindow, {
      title: 'Import Audio Tracks',
      properties: ['openFile', 'multiSelections'],
      filters: [{ name: 'Audio Files', extensions: ['mp3', 'm4a', 'wav', 'aac', 'flac', 'ogg'] }]
    });
    if (res.canceled) return [];
    return libraryStore.importFiles(res.filePaths);
  });

  ipcMain.handle('library:importFolderDialog', async () => {
    const res = await dialog.showOpenDialog(mainWindow, {
      title: 'Import Music Folder',
      properties: ['openDirectory']
    });
    if (res.canceled || !res.filePaths.length) return [];
    return libraryStore.importFolder(res.filePaths[0]);
  });

  ipcMain.handle('library:importPaths', (_, paths) => libraryStore.importFiles(paths || []));

  ipcMain.handle('library:updateMetadata', (_, trackId, payload) => {
    return libraryStore.updateMetadata(trackId, payload || {});
  });

  ipcMain.handle('library:pickImageDialog', async () => {
    const res = await dialog.showOpenDialog(mainWindow, {
      title: 'Select Cover Artwork',
      properties: ['openFile'],
      filters: [{ name: 'Images', extensions: ['jpg', 'jpeg', 'png', 'webp'] }]
    });
    if (res.canceled || !res.filePaths.length) return null;
    return res.filePaths[0];
  });

  ipcMain.handle('library:deleteTrack', (_, trackId, deleteFile) => {
    return libraryStore.deleteTrack(trackId, !!deleteFile);
  });

  ipcMain.handle('library:revealInFolder', (_, filePath) => {
    if (filePath) shell.showItemInFolder(filePath);
    return true;
  });

  ipcMain.handle('library:toggleFavorite', (_, trackId) => libraryStore.toggleFavorite(trackId));
  ipcMain.handle('library:createPlaylist', (_, name) => libraryStore.createPlaylist(name));
  ipcMain.handle('library:deletePlaylist', (_, id) => libraryStore.deletePlaylist(id));
  ipcMain.handle('library:addTrackToPlaylist', (_, plId, tId) => libraryStore.addTrackToPlaylist(plId, tId));
  ipcMain.handle('library:removeTrackFromPlaylist', (_, plId, tId) => libraryStore.removeTrackFromPlaylist(plId, tId));
  ipcMain.handle('library:storageStats', () => libraryStore.getStorageStats());
  ipcMain.handle('library:clearCache', () => libraryStore.clearCache());

  // Downloader IPC
  ipcMain.handle('downloader:search', async (_, query) => downloader.smartSearch(query));

  ipcMain.handle('downloader:downloadAlbumaty', async (_, item) => {
    sendProgress({ phase: 'analyzing', progress: 0, message: 'Resolving MP3 link...' });
    const resolved = await downloader.resolveAudioLink(item.pageUrl);
    return downloader.downloadAndEmbed({
      resolved,
      overrideTrack: null,
      libraryStore,
      onProgress: sendProgress
    });
  });

  ipcMain.handle('downloader:downloadOfficial', async (_, track, rawQuery) => {
    sendProgress({ phase: 'analyzing', progress: 0, message: 'Finding verified match on Albumaty...' });
    const resolved = await downloader.resolveTrackFromAlbumaty(track, rawQuery);
    return downloader.downloadAndEmbed({
      resolved,
      overrideTrack: track,
      libraryStore,
      onProgress: sendProgress
    });
  });

  ipcMain.handle('downloader:downloadUrl', async (_, url) => {
    sendProgress({ phase: 'analyzing', progress: 0, message: 'Analyzing direct link...' });
    const resolved = await downloader.resolveAudioLink(url);
    return downloader.downloadAndEmbed({
      resolved,
      overrideTrack: null,
      libraryStore,
      onProgress: sendProgress
    });
  });

  ipcMain.handle('app:openMusicFolder', () => shell.openPath(libraryStore.musicDir));
  ipcMain.handle('app:getVersion', () => app.getVersion());

  app.on('activate', () => {
    if (BrowserWindow.getAllWindows().length === 0) createWindow();
  });
});

app.on('window-all-closed', () => {
  if (process.platform !== 'darwin') app.quit();
});
