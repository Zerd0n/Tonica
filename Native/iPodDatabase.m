#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <gpod/itdb.h>
#import <gdk-pixbuf/gdk-pixbuf.h>

static NSString *String(const char *s) {
    return s ? ([NSString stringWithUTF8String:s] ?: @"") : @"";
}

static void SetString(gchar **value, NSString *replacement) {
    if (!replacement) return;
    g_free(*value);
    *value = g_strdup(replacement.UTF8String);
}

static NSString *NumberID(guint64 number) {
    return [NSString stringWithFormat:@"%llu", (unsigned long long)number];
}

static int Fail(NSString *reason, GError *detail) {
    fprintf(stderr, "%s%s%s\n", reason.UTF8String, detail ? ": " : "", detail ? detail->message : "");
    g_clear_error(&detail);
    return 1;
}

static NSDictionary *Identity(Itdb_Device *device) {
    const Itdb_IpodInfo *info = itdb_device_get_ipod_info(device);
    if (!info || info->ipod_generation == ITDB_IPOD_GENERATION_UNKNOWN) return @{};
    gchar *serial = itdb_device_get_sysinfo(device, "SerialNumber");
    gchar *firmware = itdb_device_get_sysinfo(device, "VisibleBuildID");
    if (!firmware) firmware = itdb_device_get_sysinfo(device, "BuildID");
    NSString *preset = @"";
    if (info->ipod_generation == ITDB_IPOD_GENERATION_VIDEO_1) preset = @"ipod-5";
    if (info->ipod_generation == ITDB_IPOD_GENERATION_VIDEO_2) preset = @"ipod-5.5";
    NSDictionary *result = @{
        @"model": String(info->model_number), @"generation": String(itdb_info_get_ipod_generation_string(info->ipod_generation)),
        @"preset": preset, @"serial": String(serial), @"firmware": String(firmware),
        @"artwork": @((BOOL)(itdb_device_supports_artwork(device) != FALSE)), @"video": @((BOOL)(itdb_device_supports_video(device) != FALSE)),
        @"photos": @((BOOL)(itdb_device_supports_photo(device) != FALSE)), @"podcasts": @((BOOL)(itdb_device_supports_podcast(device) != FALSE))
    };
    g_free(serial);
    g_free(firmware);
    return result;
}

static NSString *TrackPath(Itdb_Track *track) {
    return [String(track->ipod_path) stringByReplacingOccurrencesOfString:@":" withString:@"/"];
}

static NSString *Category(Itdb_Track *track) {
    guint32 flags = track->mediatype;
    if (flags & ITDB_MEDIATYPE_PODCAST) return (flags & ITDB_MEDIATYPE_MOVIE) ? @"videoPodcast" : @"podcast";
    if (flags & ITDB_MEDIATYPE_AUDIOBOOK) return @"audiobook";
    if (flags & ITDB_MEDIATYPE_TVSHOW) return @"tvShow";
    if (flags & ITDB_MEDIATYPE_MUSICVIDEO) return @"musicVideo";
    if (flags & ITDB_MEDIATYPE_MOVIE || track->movie_flag) return @"movie";
    return @"music";
}

static NSDictionary *TrackJSON(Itdb_Track *t) {
    return @{
        @"id": NumberID(t->id), @"persistentID": NumberID(t->dbid), @"path": TrackPath(t),
        @"title": String(t->title), @"artist": String(t->artist), @"album": String(t->album),
        @"albumArtist": String(t->albumartist), @"genre": String(t->genre), @"composer": String(t->composer),
        @"format": String(t->filetype), @"category": Category(t),
        @"duration": @(MAX(t->tracklen, 0) / 1000.0), @"size": @(t->size), @"bitrate": @(t->bitrate),
        @"number": @(t->track_nr), @"disc": @(t->cd_nr), @"year": @(t->year),
        @"rating": @(t->rating), @"playCount": @(t->playcount), @"dateAdded": @(t->time_added),
        @"bookmark": @(t->bookmark_time), @"season": @(t->season_nr), @"episode": @(t->episode_nr),
        @"hasArtwork": @((BOOL)(itdb_track_has_thumbnails(t) != FALSE))
    };
}

static NSDictionary *LibraryJSON(Itdb_iTunesDB *db) {
    NSMutableArray *tracks = [NSMutableArray array];
    NSMutableArray *playlists = [NSMutableArray array];
    for (GList *row = db->tracks; row; row = row->next) [tracks addObject:TrackJSON(row->data)];
    for (GList *row = db->playlists; row; row = row->next) {
        Itdb_Playlist *pl = row->data;
        if (itdb_playlist_is_mpl(pl)) continue;
        NSMutableArray *members = [NSMutableArray array];
        for (GList *m = pl->members; m; m = m->next) [members addObject:NumberID(((Itdb_Track *)m->data)->id)];
        [playlists addObject:@{@"id": NumberID(pl->id), @"name": String(pl->name), @"tracks": members,
                               @"editable": @((BOOL)(!pl->is_spl && !itdb_playlist_is_podcasts(pl)))}];
    }
    Itdb_Playlist *master = itdb_playlist_mpl(db);
    return @{@"name": master ? String(master->name) : @"", @"version": @(db->version),
             @"identity": Identity(db->device), @"tracks": tracks, @"playlists": playlists};
}

static NSDictionary *PhotoJSON(Itdb_PhotoDB *db) {
    NSMutableArray *albums = [NSMutableArray array];
    for (GList *row = db->photoalbums; row; row = row->next) {
        Itdb_PhotoAlbum *album = row->data;
        [albums addObject:@{@"name": String(album->name), @"count": @(g_list_length(album->members))}];
    }
    return @{@"count": @(g_list_length(db->photos)), @"albums": albums};
}

static int PrintJSON(id object) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object options:0 error:nil];
    if (!data || fwrite(data.bytes, 1, data.length, stdout) != data.length) return 1;
    return fputc('\n', stdout) == EOF;
}

static GdkPixbuf *LoadImage(NSString *path, int maximum) {
    NSURL *url = [NSURL fileURLWithPath:path];
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!source) return NULL;
    NSDictionary *options = @{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @(maximum)
    };
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!image) return NULL;

    int w = (int)CGImageGetWidth(image), h = (int)CGImageGetHeight(image);
    GdkPixbuf *pix = gdk_pixbuf_new(GDK_COLORSPACE_RGB, TRUE, 8, w, h);
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGContextRef ctx = CGBitmapContextCreate(gdk_pixbuf_get_pixels(pix), w, h, 8,
        gdk_pixbuf_get_rowstride(pix), rgb, kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(rgb);
    if (ctx) {
        CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), image);
        CGContextRelease(ctx);
        // Quartz leaves the unused byte unspecified. libgpod expects opaque RGBA.
        for (int y = 0; y < h; ++y) {
            guchar *p = gdk_pixbuf_get_pixels(pix) + y * gdk_pixbuf_get_rowstride(pix);
            for (int x = 0; x < w; ++x) p[4 * x + 3] = 255;
        }
    } else {
        g_object_unref(pix);
        pix = NULL;
    }
    CGImageRelease(image);
    return pix;
}

static NSData *EncodeImage(GdkPixbuf *pix) {
    if (!pix) return nil;
    int w = gdk_pixbuf_get_width(pix), h = gdk_pixbuf_get_height(pix);
    int stride = gdk_pixbuf_get_rowstride(pix), channels = gdk_pixbuf_get_n_channels(pix);
    NSBitmapImageRep *image = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
        pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:channels
        hasAlpha:channels == 4 isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bitmapFormat:0
        bytesPerRow:w * channels bitsPerPixel:8 * channels];
    if (!image) return nil;
    for (int y = 0; y < h; ++y)
        memcpy(image.bitmapData + y * image.bytesPerRow, gdk_pixbuf_get_pixels(pix) + y * stride, w * channels);
    return [image representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
}

static BOOL SetCover(Itdb_Track *track, id value) {
    if (!value) return YES;
    if (value == NSNull.null) {
        itdb_track_remove_thumbnails(track);
        return YES;
    }
    GdkPixbuf *pix = LoadImage(value, 320);
    if (!pix) return NO;
    BOOL ok = itdb_track_set_thumbnails_from_pixbuf(track, pix);
    g_object_unref(pix);
    return ok;
}

static void SetTags(Itdb_Track *track, NSDictionary *tags) {
    SetString(&track->title, tags[@"title"]);
    SetString(&track->artist, tags[@"artist"]);
    SetString(&track->album, tags[@"album"]);
    SetString(&track->albumartist, tags[@"albumArtist"]);
    SetString(&track->composer, tags[@"composer"]);
    SetString(&track->genre, tags[@"genre"]);
    SetString(&track->comment, tags[@"comment"]);
    SetString(&track->tvshow, tags[@"show"]);
    SetString(&track->description, tags[@"description"]);
    if (tags[@"number"]) track->track_nr = [tags[@"number"] intValue];
    if (tags[@"trackTotal"]) track->tracks = [tags[@"trackTotal"] intValue];
    if (tags[@"disc"]) track->cd_nr = [tags[@"disc"] intValue];
    if (tags[@"discTotal"]) track->cds = [tags[@"discTotal"] intValue];
    if (tags[@"year"]) track->year = [tags[@"year"] intValue];
    if (tags[@"season"]) track->season_nr = [tags[@"season"] unsignedIntValue];
    if (tags[@"episode"]) track->episode_nr = [tags[@"episode"] unsignedIntValue];
}

static guint32 MediaType(NSString *category) {
    if ([category isEqual:@"movie"]) return ITDB_MEDIATYPE_MOVIE;
    if ([category isEqual:@"musicVideo"]) return ITDB_MEDIATYPE_MUSICVIDEO;
    if ([category isEqual:@"tvShow"]) return ITDB_MEDIATYPE_TVSHOW;
    if ([category isEqual:@"videoPodcast"]) return ITDB_MEDIATYPE_VIDEO_PODCAST;
    if ([category isEqual:@"podcast"]) return ITDB_MEDIATYPE_PODCAST;
    if ([category isEqual:@"audiobook"]) return ITDB_MEDIATYPE_AUDIOBOOK;
    return ITDB_MEDIATYPE_AUDIO;
}

static Itdb_Track *AddTrack(Itdb_iTunesDB *db, NSDictionary *spec, GError **error) {
    Itdb_Track *track = itdb_track_new();
    SetTags(track, spec[@"tags"]);
    SetString(&track->filetype, spec[@"format"]);
    track->tracklen = [spec[@"milliseconds"] intValue];
    track->bitrate = [spec[@"bitrate"] intValue];
    track->samplerate = [spec[@"sampleRate"] unsignedShortValue];
    track->samplerate2 = track->samplerate;
    track->time_added = time(NULL);
    track->mediatype = MediaType(spec[@"category"]);
    track->movie_flag = (track->mediatype & (ITDB_MEDIATYPE_MOVIE | ITDB_MEDIATYPE_MUSICVIDEO | ITDB_MEDIATYPE_TVSHOW)) != 0;
    track->remember_playback_position = (track->mediatype & (ITDB_MEDIATYPE_PODCAST | ITDB_MEDIATYPE_AUDIOBOOK)) != 0;
    track->skip_when_shuffling = track->movie_flag || track->remember_playback_position;
    if (track->mediatype & ITDB_MEDIATYPE_PODCAST) track->mark_unplayed = 2;
    NSArray *chapters = spec[@"chapters"];
    for (NSDictionary *chapter in chapters) {
        gchar *title = g_strdup([chapter[@"title"] UTF8String]);
        itdb_chapterdata_add_chapter(track->chapterdata, [chapter[@"start"] unsignedIntValue], title);
        g_free(title);
    }
    itdb_track_add(db, track, -1);

    NSString *destination = spec[@"destination"];
    if (!SetCover(track, spec[@"cover"]) ||
        !itdb_cp_finalize(track, NULL, destination.fileSystemRepresentation, error)) return NULL;
    itdb_playlist_add_track(itdb_playlist_mpl(db), track, -1);
    if (track->mediatype & ITDB_MEDIATYPE_PODCAST) {
        Itdb_Playlist *podcasts = itdb_playlist_podcasts(db);
        if (!podcasts) {
            podcasts = itdb_playlist_new("Podcasts", FALSE);
            itdb_playlist_set_podcasts(podcasts);
            itdb_playlist_add(db, podcasts, -1);
        }
        itdb_playlist_add_track(podcasts, track, -1);
    }
    return track;
}

static BOOL ApplyEdits(Itdb_iTunesDB *db, NSDictionary *spec, GError **error) {
    NSMutableDictionary<NSString *, NSValue *> *tracks = [NSMutableDictionary dictionary];
    for (GList *row = db->tracks; row; row = row->next) {
        Itdb_Track *track = row->data;
        tracks[NumberID(track->id)] = [NSValue valueWithPointer:track];
    }
    for (NSString *identifier in spec[@"remove"]) {
        Itdb_Track *track = tracks[identifier].pointerValue;
        if (!track) return NO;
        for (GList *p = db->playlists; p; p = p->next) {
            Itdb_Playlist *pl = p->data;
            while (itdb_playlist_contains_track(pl, track)) itdb_playlist_remove_track(pl, track);
        }
        itdb_track_remove(track);
        [tracks removeObjectForKey:identifier];
    }
    for (NSDictionary *edit in spec[@"edits"]) {
        Itdb_Track *track = tracks[edit[@"id"]].pointerValue;
        if (!track || !SetCover(track, edit[@"cover"])) return NO;
        SetTags(track, edit[@"tags"]);
        track->time_modified = time(NULL);
    }
    NSMutableArray<NSValue *> *added = [NSMutableArray array];
    for (NSDictionary *add in spec[@"add"]) {
        Itdb_Track *track = AddTrack(db, add, error);
        if (!track) return NO;
        [added addObject:[NSValue valueWithPointer:track]];
    }
    for (NSDictionary *update in spec[@"playlists"]) {
        NSString *identifier = update[@"id"];
        Itdb_Playlist *pl = identifier ? itdb_playlist_by_id(db, strtoull(identifier.UTF8String, NULL, 10)) : NULL;
        if (identifier && (!pl || pl->is_spl || itdb_playlist_is_mpl(pl) || itdb_playlist_is_podcasts(pl))) return NO;
        if ([update[@"delete"] boolValue]) {
            if (!pl) return NO;
            itdb_playlist_remove(pl);
            continue;
        }
        NSString *name = update[@"name"];
        if (!name.length) return NO;
        if (!pl) {
            pl = itdb_playlist_new(name.UTF8String, FALSE);
            itdb_playlist_add(db, pl, -1);
        } else {
            SetString(&pl->name, name);
        }
        if (update[@"tracks"] || update[@"newTracks"]) {
            while (pl->members) itdb_playlist_remove_track(pl, pl->members->data);
            for (NSString *member in update[@"tracks"]) {
                Itdb_Track *track = tracks[member].pointerValue;
                if (!track) return NO;
                itdb_playlist_add_track(pl, track, -1);
            }
            for (NSNumber *index in update[@"newTracks"]) {
                if (index.unsignedIntegerValue >= added.count) return NO;
                itdb_playlist_add_track(pl, added[index.unsignedIntegerValue].pointerValue, -1);
            }
        }
    }
    return YES;
}

static int ApplyPhotos(const char *root, NSDictionary *spec) {
    GError *error = NULL;
    gchar *path = itdb_get_photodb_path(root);
    BOOL exists = path != NULL;
    g_free(path);
    Itdb_PhotoDB *db = exists ? itdb_photodb_parse(root, &error) : itdb_photodb_create(root);
    if (!db || error) {
        if (db) itdb_photodb_free(db);
        return Fail(@"Photo Database", error);
    }
    NSUInteger expected = g_list_length(db->photos) + [spec[@"images"] count];
    Itdb_PhotoAlbum *album = itdb_photodb_photoalbum_create(db, [spec[@"album"] UTF8String], -1);
    for (NSString *image in spec[@"images"]) {
        GdkPixbuf *pix = LoadImage(image, 1280);
        Itdb_Artwork *art = pix ? itdb_photodb_add_photo_from_pixbuf(db, pix, -1, 0, &error) : NULL;
        if (pix) g_object_unref(pix);
        if (!art || !album || error) {
            itdb_photodb_free(db);
            return Fail(@"Photo import", error);
        }
        itdb_photodb_photoalbum_add_photo(db, album, art, -1);
    }
    BOOL ok = itdb_photodb_write(db, &error);
    itdb_photodb_free(db);
    if (!ok || error) return Fail(@"Photo Database write", error);
    db = itdb_photodb_parse(root, &error);
    ok = db && !error && g_list_length(db->photos) == expected;
    if (db) itdb_photodb_free(db);
    return ok ? PrintJSON(@{@"ok": @YES}) : Fail(@"Photo Database validation", error);
}

static BOOL IsStage(NSString *path) {
    NSString *name = path.lastPathComponent;
    return [name hasPrefix:@"tonica-stage-"] && [[NSUUID alloc] initWithUUIDString:[name substringFromIndex:13]] != nil;
}

static void ReportLibraryMessage(const gchar *message) { fputs(message, stderr); }

int main(int argc, const char *argv[]) {
    g_set_print_handler(ReportLibraryMessage);
    @autoreleasepool {
        if (argc < 3) return Fail(@"Usage: tonica-ipoddb command directory [argument]", NULL);
        NSString *cmd = String(argv[1]), *path = String(argv[2]);
        const char *root = path.fileSystemRepresentation;
        GError *error = NULL;
        if ([cmd isEqual:@"identify"]) {
            Itdb_Device *dev = itdb_device_new();
            itdb_device_set_mountpoint(dev, root);
            NSDictionary *result = Identity(dev);
            itdb_device_free(dev);
            return PrintJSON(result);
        }
        if ([cmd isEqual:@"photos"]) {
            gchar *photoPath = itdb_get_photodb_path(root);
            if (!photoPath) return PrintJSON(@{@"count": @0, @"albums": @[]});
            g_free(photoPath);
            Itdb_PhotoDB *db = itdb_photodb_parse(root, &error);
            if (!db || error) {
                if (db) itdb_photodb_free(db);
                return Fail(@"Photo Database read", error);
            }
            NSDictionary *result = PhotoJSON(db);
            itdb_photodb_free(db);
            return PrintJSON(result);
        }
        if ([cmd isEqual:@"fixture"] && argc == 4 && IsStage(path)) {
            gchar *existing = itdb_get_itunesdb_path(root);
            if (existing) { g_free(existing); return Fail(@"Fixture already exists", NULL); }
            BOOL ok = itdb_init_ipod(root, argv[3], "Tonica Fixture", &error);
            return ok && !error ? 0 : Fail(@"Fixture creation", error);
        }

        Itdb_iTunesDB *db = itdb_parse(root, &error);
        if (!db || error || !itdb_playlist_mpl(db)) {
            if (db) itdb_free(db);
            return Fail(@"iTunesDB read", error);
        }

        int status = 0;
        if ([cmd isEqual:@"read"]) {
            status = PrintJSON(LibraryJSON(db));
        } else if ([cmd isEqual:@"cover"] && argc == 4) {
            Itdb_Track *track = itdb_track_by_id(db, (guint32)strtoul(argv[3], NULL, 10));
            GdkPixbuf *pix = track ? itdb_track_get_thumbnail(track, 160, 160) : NULL;
            NSData *data = EncodeImage(pix);
            if (pix) g_object_unref(pix);
            status = PrintJSON(@{@"image": [data base64EncodedStringWithOptions:0] ?: @""});
        } else if (([cmd isEqual:@"apply"] || [cmd isEqual:@"apply-photos"]) && argc == 4 &&
                   IsStage(path) && [Identity(db->device)[@"preset"] length] > 0) {
            NSData *input = [NSData dataWithContentsOfFile:String(argv[3])];
            NSDictionary *spec = input ? [NSJSONSerialization JSONObjectWithData:input options:0 error:nil] : nil;
            if (![spec isKindOfClass:NSDictionary.class]) status = Fail(@"Invalid manifest", NULL);
            else if ([cmd isEqual:@"apply-photos"]) status = ApplyPhotos(root, spec);
            else if (!ApplyEdits(db, spec, &error) || !itdb_write(db, &error) || error)
                status = Fail(@"Staged iTunesDB update", error);
            else status = PrintJSON(LibraryJSON(db));
        } else {
            status = Fail(@"Unsupported command or write target", NULL);
        }
        itdb_free(db);
        return status;
    }
}
