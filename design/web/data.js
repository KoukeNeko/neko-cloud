// Shared sample data for the three web Files directions. Same folder, same files, same moment.
window.NEKO = {
  libraries: [
    { name: "家用 NAS", total: 4e12, used: 2.71e12, icon: "dns" },
    { name: "相片庫", total: 2e12, used: 1.12e12, icon: "photo_library" },
    { name: "外接硬碟", total: 1e12, used: 0.86e12, icon: "usb" },
  ],
  path: ["家用 NAS", "文件"],
  tree: ["2026 報稅", "合約", "保險", "學校", "掃描"],
  folders: [
    { name: "2026 報稅", items: 14, mtime: "今天 09:12", owner: "我" },
    { name: "合約", items: 22, mtime: "11月18日", owner: "我" },
    { name: "保險", items: 6, mtime: "10月2日", owner: "我" },
    { name: "學校", items: 31, mtime: "昨天 21:40", owner: "kid", shared: true },
    { name: "掃描", items: 128, mtime: "11月20日", owner: "我" },
  ],
  files: [
    { name: "房屋租賃契約_2026.pdf", kind: "pdf", size: "2.4 MB", mtime: "今天 10:05", owner: "我", pinned: true },
    { name: "家庭預算.xlsx", kind: "xls", size: "86 KB", mtime: "昨天 22:18", owner: "mom", shared: true },
    { name: "京都行程.docx", kind: "doc", size: "1.1 MB", mtime: "11月24日", owner: "我" },
    { name: "護照掃描.jpg", kind: "img", size: "3.8 MB", mtime: "11月20日", owner: "我" },
    { name: "家庭聚會簡報.pptx", kind: "ppt", size: "12.6 MB", mtime: "11月16日", owner: "kid" },
    { name: "車庫監視器_1103.mp4", kind: "vid", size: "1.2 GB", mtime: "11月3日", owner: "我" },
    { name: "會議錄音_0412.m4a", kind: "aud", size: "48 MB", mtime: "4月12日", owner: "我" },
    { name: "發票備份.zip", kind: "zip", size: "230 MB", mtime: "3月30日", owner: "我" },
    { name: "讀我.txt", kind: "txt", size: "2 KB", mtime: "2025年8月1日", owner: "我" },
  ],
  suggested: [
    { file: 0, why: "你 3 小時前開過" },
    { file: 1, why: "mom 昨天修改" },
    { file: 2, why: "你這週常開" },
    { file: 3, why: "加到常用" },
  ],
  uploads: [
    { name: "IMG_4821.HEIC", pct: 100 },
    { name: "年終聚餐.mov", pct: 64 },
    { name: "保單掃描.pdf", pct: 0 },
  ],
  kinds: {
    pdf: { label: "PDF", color: "#D93025", icon: "picture_as_pdf" },
    xls: { label: "XLSX", color: "#188038", icon: "table_chart" },
    doc: { label: "DOCX", color: "#1A73E8", icon: "description" },
    img: { label: "JPG", color: "#9A4F00", icon: "image" },
    ppt: { label: "PPTX", color: "#A84E00", icon: "slideshow" },
    vid: { label: "MP4", color: "#8430CE", icon: "movie" },
    aud: { label: "M4A", color: "#00838F", icon: "graphic_eq" },
    zip: { label: "ZIP", color: "#5F6368", icon: "folder_zip" },
    txt: { label: "TXT", color: "#5F6368", icon: "article" },
  },
};
window.TB = (n) => (n / 1e12).toFixed(2) + " TB";
