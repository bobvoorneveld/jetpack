import vue from "@vitejs/plugin-vue";
import { viteSingleFile } from "vite-plugin-singlefile";
export default {
  plugins: [vue(), viteSingleFile()],
  server: { proxy: { "/health": "http://127.0.0.1:18080" } },
};
