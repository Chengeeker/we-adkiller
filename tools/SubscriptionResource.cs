using System;
using System.IO;
using System.IO.Compression;
using System.Text;

namespace AdFilter {
    public static class SubscriptionResource {
        public const int ResourceId = 44165;
        public const string Style = "<style id=\"local-subscription-ad-filter-v1\">.horizon-msg-card-wrap.js_msg_card_item[data-viewtype=\"4\"][data-title=\"\u5e7f\u544a\"]{display:none!important}</style>";

        static int Locate(byte[] data, int id, out int count) {
            if (data.Length < 18 || BitConverter.ToUInt32(data, 0) != 5) throw new InvalidDataException("Unsupported package format");
            count = BitConverter.ToUInt16(data, 8);
            int aliases = BitConverter.ToUInt16(data, 10);
            int headerEnd = checked(12 + (count + 1) * 6 + aliases * 4);
            if (count == 0 || headerEnd > data.Length) throw new InvalidDataException("Invalid index");
            int found = -1, previousId = -1;
            uint previous = (uint)headerEnd;
            for (int i = 0; i <= count; i++) {
                int entry = 12 + i * 6;
                int entryId = BitConverter.ToUInt16(data, entry);
                uint offset = BitConverter.ToUInt32(data, entry + 2);
                if (offset < previous || offset > data.Length) throw new InvalidDataException("Invalid offset");
                if (i < count) {
                    if (entryId <= previousId) throw new InvalidDataException("Unordered resource IDs");
                    if (entryId == id) found = i;
                    previousId = entryId;
                }
                previous = offset;
            }
            if (previous != data.Length || found < 0) throw new InvalidDataException("Missing resource or invalid length");
            return found;
        }

        public static byte[] Read(byte[] data, int id) {
            int count;
            int index = Locate(data, id, out count);
            int start = checked((int)BitConverter.ToUInt32(data, 14 + index * 6));
            int end = checked((int)BitConverter.ToUInt32(data, 20 + index * 6));
            var result = new byte[end - start];
            Buffer.BlockCopy(data, start, result, 0, result.Length);
            return result;
        }

        public static byte[] Replace(byte[] data, int id, byte[] replacement) {
            int count;
            int index = Locate(data, id, out count);
            int start = checked((int)BitConverter.ToUInt32(data, 14 + index * 6));
            int end = checked((int)BitConverter.ToUInt32(data, 20 + index * 6));
            int delta = checked(replacement.Length - (end - start));
            var result = new byte[checked(data.Length + delta)];
            Buffer.BlockCopy(data, 0, result, 0, start);
            Buffer.BlockCopy(replacement, 0, result, start, replacement.Length);
            Buffer.BlockCopy(data, end, result, start + replacement.Length, data.Length - end);
            for (int i = index + 1; i <= count; i++) {
                int offset = 14 + i * 6;
                uint value = checked((uint)((long)BitConverter.ToUInt32(data, offset) + delta));
                Buffer.BlockCopy(BitConverter.GetBytes(value), 0, result, offset, 4);
            }
            Locate(result, id, out count);
            return result;
        }

        public static string Decode(byte[] compressed) {
            using (var input = new MemoryStream(compressed))
            using (var gzip = new GZipStream(input, CompressionMode.Decompress))
            using (var output = new MemoryStream()) {
                var buffer = new byte[8192];
                int n;
                while ((n = gzip.Read(buffer, 0, buffer.Length)) != 0) {
                    if (output.Length + n > 16 * 1024 * 1024) throw new InvalidDataException("Resource too large");
                    output.Write(buffer, 0, n);
                }
                return new UTF8Encoding(false, true).GetString(output.ToArray());
            }
        }

        public static byte[] Patch(byte[] package) {
            string html = Decode(Read(package, ResourceId));
            if (!html.Contains("\"data-title\":\"\u5e7f\u544a\"") || !html.Contains("4===e.msg_view_type") ||
                !html.Contains("horizon-msg-card-wrap js_msg_card_item") ||
                html.IndexOf("</head>", StringComparison.Ordinal) != html.LastIndexOf("</head>", StringComparison.Ordinal) ||
                !html.Contains("</head>") || html.Contains("local-subscription-ad-filter-v1")) {
                throw new InvalidDataException("Unexpected subscription page structure");
            }
            byte[] bytes = Encoding.UTF8.GetBytes(html.Replace("</head>", Style + "</head>"));
            using (var output = new MemoryStream()) {
                using (var gzip = new GZipStream(output, CompressionMode.Compress, true)) { gzip.Write(bytes, 0, bytes.Length); }
                return Replace(package, ResourceId, output.ToArray());
            }
        }

        public static bool IsPatchOf(byte[] original, byte[] patched) {
            string before = Decode(Read(original, ResourceId));
            string after = Decode(Read(patched, ResourceId));
            if (after != before.Replace("</head>", Style + "</head>")) return false;
            byte[] restored = Replace(patched, ResourceId, Read(original, ResourceId));
            if (restored.Length != original.Length) return false;
            for (int i = 0; i < original.Length; i++) if (restored[i] != original[i]) return false;
            return true;
        }
    }
}
