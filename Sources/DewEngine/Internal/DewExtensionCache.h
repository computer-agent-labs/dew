// Per-extension manifest and icon cache plus PNG fast-path reading, as pure CEF-free code for DewExtensions.mm and
// DewEngineTests.
//
// Packed/Web Store extensions live in version-immutable directories (`Extensions/<id>/<version>_0`): once read, a
// refresh with the same profile directory, version, and path reuses the parsed manifest, content-script matches, popup
// metadata, extension icon PNG, and lazily-loaded action default_icon PNG with zero disk I/O. Unpacked extensions check
// `stat()` (mtime, size, inode) on manifest.json and the resolved icon file(s) so reloading a dev extension after an
// in-place edit picks up the updated manifest or icon immediately.
#pragma once

#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>

#include <stdint.h>
#include <string.h>
#include <sys/stat.h>

#include <map>
#include <string>

NS_ASSUME_NONNULL_BEGIN

namespace dew::extcache {

struct FileStamp {
  bool exists = false;
  int64_t mtimeSec = 0;
  int64_t mtimeNsec = 0;
  int64_t size = 0;
  uint64_t inode = 0;

  bool operator==(const FileStamp& o) const {
    if (exists != o.exists) {
      return false;
    }
    if (!exists) {
      return true;
    }
    return mtimeSec == o.mtimeSec && mtimeNsec == o.mtimeNsec && size == o.size && inode == o.inode;
  }
  bool operator!=(const FileStamp& o) const { return !(*this == o); }
};

inline FileStamp StatFile(NSString* _Nullable path) {
  FileStamp stamp;
  if (!path.length) {
    return stamp;
  }
  struct stat st;
  if (stat(path.fileSystemRepresentation, &st) == 0) {
    stamp.exists = true;
    stamp.mtimeSec = st.st_mtimespec.tv_sec;
    stamp.mtimeNsec = st.st_mtimespec.tv_nsec;
    stamp.size = st.st_size;
    stamp.inode = st.st_ino;
  }
  return stamp;
}

inline uint32_t ReadBE32(const uint8_t* p) {
  return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

// Validates the 8-byte PNG signature plus chunk structure (IHDR with non-zero dimensions, at least one IDAT, and a
// complete IEND within the buffer) without decoding pixel data. Truncated or corrupt PNGs fail this check and fall
// through to NSBitmapImageRep (returning nil so callers can fall back to action.default_icon).
inline bool IsPNGData(NSData* _Nullable data) {
  static constexpr uint8_t kPNGSignature[8] = {0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A};
  const NSUInteger len = data.length;
  // Minimum valid PNG: 8 sig + 25 IHDR + 12 IDAT + 12 IEND = 57 bytes.
  if (len < 57) {
    return false;
  }
  const uint8_t* bytes = (const uint8_t*)data.bytes;
  if (memcmp(bytes, kPNGSignature, sizeof(kPNGSignature)) != 0) {
    return false;
  }
  // First chunk must be IHDR (length 13).
  if (ReadBE32(bytes + 8) != 13 || memcmp(bytes + 12, "IHDR", 4) != 0) {
    return false;
  }
  const uint32_t width = ReadBE32(bytes + 16);
  const uint32_t height = ReadBE32(bytes + 20);
  const uint8_t compression = bytes[26];
  const uint8_t filter = bytes[27];
  const uint8_t interlace = bytes[28];
  if (width == 0 || height == 0 || compression != 0 || filter != 0 || interlace > 1) {
    return false;
  }
  bool sawIDAT = false;
  bool sawIEND = false;
  NSUInteger pos = 8;
  while (pos + 12 <= len) {
    const uint32_t chunkLen = ReadBE32(bytes + pos);
    if (chunkLen > len - pos - 12) {
      return false;  // truncated chunk
    }
    const uint8_t* type = bytes + pos + 4;
    if (memcmp(type, "IDAT", 4) == 0) {
      sawIDAT = true;
    } else if (memcmp(type, "IEND", 4) == 0) {
      if (chunkLen != 0) {
        return false;
      }
      sawIEND = true;
      break;
    }
    pos += 12 + (NSUInteger)chunkLen;
  }
  return sawIDAT && sawIEND;
}

// Fast-path structurally valid PNGs so we skip NSBitmapImageRep decode + PNG re-encode; fall back to AppKit bitmap
// conversion for non-PNG image formats Chrome accepts (JPEG, GIF, BMP, TIFF, ICO, WebP) and reject corrupt/truncated
// files so callers can fall back to action.default_icon.
inline NSData* _Nullable NormalizeIconDataToPNG(NSData* _Nullable data) {
  if (!data.length) {
    return nil;
  }
  if (IsPNGData(data)) {
    return data;
  }
  NSBitmapImageRep* rep = [NSBitmapImageRep imageRepWithData:data];
  if (!rep) {
    return nil;
  }
  return [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] ?: data;
}

inline NSString* _Nullable ResolveIconPath(NSString* _Nullable dir, NSString* _Nullable rel) {
  if (!dir.length || !rel.length) {
    return nil;
  }
  return [dir stringByAppendingPathComponent:[rel hasPrefix:@"/"] ? [rel substringFromIndex:1] : rel];
}

inline NSData* _Nullable ReadIconPNGAtPath(NSString* _Nullable path) {
  if (!path.length) {
    return nil;
  }
  NSData* data = [NSData dataWithContentsOfFile:path];
  return NormalizeIconDataToPNG(data);
}

inline NSData* _Nullable ReadIconPNG(NSString* _Nullable dir, NSString* _Nullable rel) {
  return ReadIconPNGAtPath(ResolveIconPath(dir, rel));
}

inline NSString* _Nullable LargestIconPath(id _Nullable icons) {
  if ([icons isKindOfClass:NSString.class]) {
    return icons;
  }
  if (![icons isKindOfClass:NSDictionary.class]) {
    return nil;
  }
  NSString* best = nil;
  int bestSize = -1;
  for (NSString* k in icons) {
    int size = k.intValue;
    if (size > bestSize && [icons[k] isKindOfClass:NSString.class]) {
      bestSize = size;
      best = icons[k];
    }
  }
  return best;
}

inline NSDictionary* _Nullable ActionDict(NSDictionary* _Nullable manifest) {
  if (![manifest isKindOfClass:NSDictionary.class]) {
    return nil;
  }
  for (NSString* key in @[ @"action", @"browser_action", @"page_action" ]) {
    if ([manifest[key] isKindOfClass:NSDictionary.class]) {
      return manifest[key];
    }
  }
  return nil;
}

inline NSArray<NSString*>* ContentScriptMatches(NSDictionary* _Nullable manifest) {
  NSMutableArray<NSString*>* out = [NSMutableArray array];
  id scripts = [manifest isKindOfClass:NSDictionary.class] ? manifest[@"content_scripts"] : nil;
  for (id script in [scripts isKindOfClass:NSArray.class] ? scripts : @[]) {
    id matches = [script isKindOfClass:NSDictionary.class] ? script[@"matches"] : nil;
    for (id match in [matches isKindOfClass:NSArray.class] ? matches : @[]) {
      if ([match isKindOfClass:NSString.class] && ![out containsObject:match]) {
        [out addObject:match];
      }
    }
  }
  return out;
}

struct CachedExtension {
  NSString* _Nullable profileDir = nil;
  NSString* _Nullable version = nil;
  NSString* _Nullable rawPath = nil;
  bool unpacked = false;
  NSString* _Nullable dir = nil;
  NSDictionary* _Nullable manifest = nil;
  NSArray<NSString*>* contentScriptMatches = @[];
  bool hasPopup = false;
  NSString* _Nullable popupPath = nil;
  NSData* _Nullable iconPNG = nil;
  // Unpacked invalidation stamps (only stat'd when unpacked == true).
  FileStamp manifestStamp;
  NSString* _Nullable primaryIconPath = nil;
  FileStamp primaryIconStamp;
  NSString* _Nullable fallbackIconPath = nil;
  FileStamp fallbackIconStamp;
  // Lazily-populated action default_icon PNG (preserved across refreshes while the entry stays valid).
  bool hasActionDefaultIcon = false;
  NSData* _Nullable actionDefaultIcon = nil;
  NSString* _Nullable actionDefaultIconPath = nil;
  FileStamp actionDefaultIconStamp;
};

struct LookupResult {
  NSString* _Nullable dir = nil;
  NSDictionary* _Nullable manifest = nil;
  NSArray<NSString*>* contentScriptMatches = @[];
  bool hasPopup = false;
  NSString* _Nullable popupPath = nil;
  NSData* _Nullable iconPNG = nil;
  bool cacheHit = false;
};

class ExtensionManifestCache {
 public:
  // Looks up cached metadata for `identifier`, or loads manifest.json and its icon from disk on miss.
  // `resolveDir` is only invoked on a cache miss.
  LookupResult LookupOrLoad(NSString* identifier, NSString* _Nullable profileDir, NSString* _Nullable version,
                            NSString* _Nullable rawPath, bool unpacked,
                            NSString* _Nullable (^resolveDir)(void)) {
    const std::string key = identifier.UTF8String ?: "";
    auto it = entries_.find(key);
    if (it != entries_.end() && IsEntryCurrent(it->second, profileDir, version, rawPath, unpacked)) {
      hits_++;
      return ResultFromEntry(it->second, /*hit=*/true);
    }

    misses_++;
    NSString* dir = resolveDir ? resolveDir() : nil;
    NSDictionary* manifest = nil;
    FileStamp manifestStamp;
    if (dir.length) {
      NSString* manifestPath = [dir stringByAppendingPathComponent:@"manifest.json"];
      if (unpacked) {
        manifestStamp = StatFile(manifestPath);
      }
      NSData* data = [NSData dataWithContentsOfFile:manifestPath];
      id parsed = data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingFragmentsAllowed error:nil] : nil;
      if ([parsed isKindOfClass:NSDictionary.class]) {
        manifest = parsed;
      }
    }

    if (!manifest) {
      // Never cache a failed or missing manifest read as a hit; drop any stale entry (and its cached action icon).
      entries_.erase(key);
      LookupResult empty;
      empty.dir = dir;
      return empty;
    }

    CachedExtension entry;
    entry.profileDir = [profileDir ?: @"" copy];
    entry.version = [version ?: @"" copy];
    entry.rawPath = [rawPath ?: @"" copy];
    entry.unpacked = unpacked;
    entry.dir = [dir copy];
    entry.manifest = manifest;
    entry.manifestStamp = manifestStamp;
    entry.contentScriptMatches = ContentScriptMatches(manifest);

    NSDictionary* action = ActionDict(manifest);
    NSString* popup = [action[@"default_popup"] isKindOfClass:NSString.class] ? action[@"default_popup"] : nil;
    entry.hasPopup = popup.length > 0;
    entry.popupPath = popup.length ? [popup copy] : nil;

    NSString* primaryRel = LargestIconPath(manifest[@"icons"]);
    entry.primaryIconPath = ResolveIconPath(dir, primaryRel);
    if (unpacked && entry.primaryIconPath.length) {
      entry.primaryIconStamp = StatFile(entry.primaryIconPath);
    }
    entry.iconPNG = ReadIconPNGAtPath(entry.primaryIconPath);
    if (!entry.iconPNG) {
      NSString* fallbackRel = LargestIconPath(action[@"default_icon"]);
      entry.fallbackIconPath = ResolveIconPath(dir, fallbackRel);
      if (unpacked && entry.fallbackIconPath.length) {
        entry.fallbackIconStamp = StatFile(entry.fallbackIconPath);
      }
      entry.iconPNG = ReadIconPNGAtPath(entry.fallbackIconPath);
    }

    entries_[key] = entry;
    return ResultFromEntry(entries_[key], /*hit=*/false);
  }

  // Returns the lazily cached action `default_icon` PNG for `identifier`, preserving it across refreshes while the
  // extension's entry remains valid. Re-reads automatically if an unpacked extension's action icon changed on disk.
  NSData* _Nullable ActionDefaultIcon(NSString* identifier) {
    const std::string key = identifier.UTF8String ?: "";
    auto it = entries_.find(key);
    if (it == entries_.end() || !it->second.manifest) {
      return nil;
    }
    CachedExtension& entry = it->second;
    if (entry.hasActionDefaultIcon) {
      if (!entry.unpacked || !entry.actionDefaultIconPath.length ||
          StatFile(entry.actionDefaultIconPath) == entry.actionDefaultIconStamp) {
        return entry.actionDefaultIcon;
      }
      // Unpacked extension's action icon file changed on disk: re-read.
      entry.actionDefaultIconStamp = StatFile(entry.actionDefaultIconPath);
      entry.actionDefaultIcon = ReadIconPNGAtPath(entry.actionDefaultIconPath);
      actionIconLoads_++;
      return entry.actionDefaultIcon;
    }

    NSDictionary* action = ActionDict(entry.manifest);
    entry.actionDefaultIconPath = ResolveIconPath(entry.dir, LargestIconPath(action[@"default_icon"]));
    if (entry.unpacked && entry.actionDefaultIconPath.length) {
      entry.actionDefaultIconStamp = StatFile(entry.actionDefaultIconPath);
    }
    if (entry.actionDefaultIconPath.length && [entry.actionDefaultIconPath isEqualToString:entry.primaryIconPath]) {
      // Reuse the extension icon bytes already loaded from the same path.
      entry.actionDefaultIcon = entry.iconPNG;
    } else if (entry.actionDefaultIconPath.length && [entry.actionDefaultIconPath isEqualToString:entry.fallbackIconPath]) {
      entry.actionDefaultIcon = entry.iconPNG;
    } else {
      entry.actionDefaultIcon = ReadIconPNGAtPath(entry.actionDefaultIconPath);
      if (entry.actionDefaultIconPath.length) {
        actionIconLoads_++;
      }
    }
    entry.hasActionDefaultIcon = true;
    return entry.actionDefaultIcon;
  }

  void PruneNotIn(NSSet<NSString*>* activeIDs) {
    for (auto it = entries_.begin(); it != entries_.end();) {
      if (![activeIDs containsObject:@(it->first.c_str())]) {
        it = entries_.erase(it);
      } else {
        ++it;
      }
    }
  }

  void Clear() { entries_.clear(); }

  size_t count() const { return entries_.size(); }
  uint64_t hits() const { return hits_; }
  uint64_t misses() const { return misses_; }
  uint64_t actionIconLoads() const { return actionIconLoads_; }

 private:
  bool IsEntryCurrent(const CachedExtension& entry, NSString* _Nullable profileDir, NSString* _Nullable version,
                      NSString* _Nullable rawPath, bool unpacked) const {
    if (!entry.manifest || !entry.dir.length) {
      return false;
    }
    if (entry.unpacked != unpacked) {
      return false;
    }
    if (![entry.profileDir ?: @"" isEqualToString:profileDir ?: @""]) {
      return false;
    }
    if (![entry.version ?: @"" isEqualToString:version ?: @""]) {
      return false;
    }
    if (![entry.rawPath ?: @"" isEqualToString:rawPath ?: @""]) {
      return false;
    }
    if (unpacked) {
      NSString* manifestPath = [entry.dir stringByAppendingPathComponent:@"manifest.json"];
      if (StatFile(manifestPath) != entry.manifestStamp) {
        return false;
      }
      if (entry.primaryIconPath.length && StatFile(entry.primaryIconPath) != entry.primaryIconStamp) {
        return false;
      }
      if (entry.fallbackIconPath.length && StatFile(entry.fallbackIconPath) != entry.fallbackIconStamp) {
        return false;
      }
    }
    return true;
  }

  static LookupResult ResultFromEntry(const CachedExtension& entry, bool hit) {
    LookupResult r;
    r.dir = entry.dir;
    r.manifest = entry.manifest;
    r.contentScriptMatches = entry.contentScriptMatches;
    r.hasPopup = entry.hasPopup;
    r.popupPath = entry.popupPath;
    r.iconPNG = entry.iconPNG;
    r.cacheHit = hit;
    return r;
  }

  std::map<std::string, CachedExtension> entries_;
  uint64_t hits_ = 0;
  uint64_t misses_ = 0;
  uint64_t actionIconLoads_ = 0;
};

}  // namespace dew::extcache

NS_ASSUME_NONNULL_END
