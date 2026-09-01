# VistaPlayer for Apple Watch — Support

Need help? This page covers setup and troubleshooting. If your question isn't answered here, email us at **zfwkqns@gmail.com** and we'll get back to you as soon as possible.

## Getting started

1. **Start the server on your Mac** — run the free companion server script:
   ```bash
   python3 vistaplayer-server.py ~/Movies --port 8000
   ```
   Replace `~/Movies` with the folder where your media lives.
2. **Connect on your watch** — open VistaPlayer → Settings → enter your Mac's local IP and port (e.g. `192.168.1.5:8000`).
3. **Browse & download** — in the Downloads tab, browse folders on your Mac and tap a file to download it to the watch.
4. **Play** — downloaded files appear in your Library. Tap to play.

> Tip: your Mac and Apple Watch must be on the same local network. Find your Mac's IP in System Settings → Wi-Fi.

## FAQ

**Q: Which formats are supported?**
A: MP3, M4A, AAC, WAV, MP4, MOV and M4V play natively. FLAC, OGG and Opus are supported through a built-in audio engine (playback speed is fixed at 1.0× on that engine).

**Q: Downloads fail or the watch can't reach my Mac?**
A: Check that: ① the Mac server is running; ② the watch and Mac are on the same Wi-Fi network; ③ the IP and port are entered correctly; ④ your Mac's firewall allows incoming connections on that port.

**Q: How do I get lyrics?**
A: Place a `.lrc` file with the same name as the audio file in the same folder on your Mac — it will be matched automatically after download. Tap the album artwork on the player screen for full-screen scrolling lyrics.

**Q: Music stops when I leave the player?**
A: Enable "Background Audio" in Settings. Audio then keeps playing after you leave the player or lower your wrist; video always stops when you exit.

**Q: Running out of storage on the watch?**
A: Check storage usage in Library or Settings and delete files you no longer need. Downloads are automatically organized by type (Audio / Video / Other).

**Q: How do playlists work?**
A: Open the queue panel from the player to skip to previous/next tracks, switch between loop / shuffle / repeat-one modes, and enjoy automatic play-next.

**Q: Which languages are supported?**
A: The app interface is available in 50 languages. It follows your system language by default; you can change it manually in Settings → General → Language.

## Contact

- Email: **zfwkqns@gmail.com**
- When reporting an issue, please include: your Apple Watch model, watchOS version, what happened, and the steps to reproduce it (screenshots help!).

---

*中文版本：见 `store/Chinese (Simplified)/support.md`。*
