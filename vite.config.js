export default {
  server: {
    watch: {
      // Tauri watches the Rust project. Vite only needs the frontend files.
      ignored: [/(?:^|[\\/])src-tauri(?:[\\/]|$)/],
    },
  },
};
