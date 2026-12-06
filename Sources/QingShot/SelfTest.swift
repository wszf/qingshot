import AppKit
import Vision

@MainActor enum SelfTest {
    static func run() {
        var failures = 0
        func check(_ condition:Bool,_ label:String) {print("\(condition ? "PASS" : "FAIL") \(label)");if !condition {failures += 1}}
        let escape = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:0,context:nil,characters:"\u{1b}",charactersIgnoringModifiers:"\u{1b}",isARepeat:false,keyCode:53)!
        check(CaptureKeyRouter.action(escape) == .cancel,"Esc key routes to cancel")
        let appearanceSuite = "qingshot.appearance.self-test"
        let appearanceDefaults = UserDefaults(suiteName:appearanceSuite)!
        appearanceDefaults.removePersistentDomain(forName:appearanceSuite)
        check(AppAppearance.stored(in:appearanceDefaults) == .system,"Appearance defaults to system")
        appearanceDefaults.set(AppAppearance.dark.rawValue,forKey:AppAppearance.defaultsKey)
        check(AppAppearance.stored(in:appearanceDefaults) == .dark,"Appearance setting persists")
        appearanceDefaults.removePersistentDomain(forName:appearanceSuite)
        check(AppAppearance.light.appearance?.name == .aqua && AppAppearance.dark.appearance?.name == .darkAqua && AppAppearance.system.appearance == nil,"Appearance maps to NSAppearance")
        let suite = "qingshot.post-capture.self-test"
        let defaults = UserDefaults(suiteName:suite)!
        defaults.removePersistentDomain(forName:suite)
        check(PostCaptureMode.stored(in:defaults) == .editor,"Post-capture editing defaults to centered editor")
        PostCaptureMode.save(.inline,in:defaults)
        check(PostCaptureMode.stored(in:defaults) == .inline,"Post-capture editing mode persists")
        defaults.removePersistentDomain(forName:suite)
        let panelScreen = NSRect(x:0,y:0,width:1512,height:949)
        let bigPanel = PostCaptureLayout.panelSize(image:CGSize(width:3024,height:1964),pixelScale:2,screen:panelScreen)
        check(bigPanel.width <= panelScreen.width*0.7+0.5 && bigPanel.height <= panelScreen.height*0.7+0.5,"Centered editor stays within 70% of the screen")
        check(bigPanel.height > 500,"Large capture fills the available panel height")
        let smallPanel = PostCaptureLayout.panelSize(image:CGSize(width:400,height:300),pixelScale:2,screen:panelScreen)
        check(smallPanel.width == PostCaptureLayout.minWidth,"Small capture keeps the minimum panel width")
        check(PostCaptureLayout.canvasScale(image:CGSize(width:400,height:300),pixelScale:2,available:CGSize(width:600,height:400)) == 1,"Small capture is not enlarged")
        let centered = PostCaptureLayout.centeredOrigin(size:CGSize(width:600,height:400),in:panelScreen)
        check(centered.x == panelScreen.midX-300 && centered.y == panelScreen.midY-200,"Centered editor is centered on its screen")
        let toolbarScreen = NSRect(x:-3008,y:-669,width:3008,height:1692)
        let toolbarSize = CGSize(width:700,height:44)
        let topSelection = NSRect(x:-2000,y:700,width:400,height:300)
        let toolbarBelow = InlineToolbarLayout.frame(selection:topSelection,size:toolbarSize,screen:toolbarScreen)
        check(toolbarBelow.maxY <= topSelection.minY,"Inline toolbar is placed below the selection")
        let bottomSelection = NSRect(x:-2000,y:-650,width:400,height:250)
        let toolbarAbove = InlineToolbarLayout.frame(selection:bottomSelection,size:toolbarSize,screen:toolbarScreen)
        check(toolbarAbove.minY >= bottomSelection.maxY,"Inline toolbar moves above when the bottom is full")
        let tallSelection = NSRect(x:-2000,y:-600,width:400,height:1500)
        let toolbarInside = InlineToolbarLayout.frame(selection:tallSelection,size:toolbarSize,screen:toolbarScreen)
        check(toolbarInside.minY >= toolbarScreen.minY+7.5 && toolbarInside.maxY <= toolbarScreen.maxY-7.5,"Inline toolbar never leaves the screen")
        let edgeSelection = NSRect(x:-3005,y:0,width:100,height:100)
        let toolbarEdge = InlineToolbarLayout.frame(selection:edgeSelection,size:toolbarSize,screen:toolbarScreen)
        check(toolbarEdge.minX >= toolbarScreen.minX+7.5 && toolbarEdge.maxX <= toolbarScreen.maxX-7.5,"Inline toolbar is clamped horizontally")
        let demo = Renderer.demo()
        check(demo.pixelSize == CGSize(width:1200,height:760),"Exact pixel dimensions")
        let mark = Mark(tool:.redact,points:[CGPoint(x:50,y:50),CGPoint(x:180,y:140)],color:.red,width:5)
        let rendered = Renderer.render(demo,marks:[mark])
        let bitmap = NSBitmapImageRep(data:rendered.png!)!
        let c = bitmap.colorAt(x:100,y:100)!.usingColorSpace(.deviceRGB)!
        check(c.redComponent < 0.15 && c.alphaComponent > 0.99,"Opaque redaction at correct top-left coordinates")
        let crop = Renderer.crop(rendered,rect:CGRect(x:50,y:50,width:130,height:90))
        check(crop.pixelSize == CGSize(width:130,height:90),"Crop pixel bounds")
        let cc = NSBitmapImageRep(data:crop.png!)!.colorAt(x:50,y:40)!.usingColorSpace(.deviceRGB)!
        check(cc.redComponent < 0.15,"Crop content matches selection")
        let backdrop = Renderer.render(demo,marks:[],backdrop:.mint,padding:64)
        check(backdrop.pixelSize == CGSize(width:1328,height:888),"Backdrop padding")
        func markerImage(_ size:CGSize,_ marker:CGRect) -> CGImage {
            let image = Renderer.bitmap(size:size) {
                NSColor(hex:0x203040).setFill(); NSBezierPath(rect:CGRect(origin:.zero,size:size)).fill()
                NSColor.red.setFill(); NSBezierPath(rect:marker).fill()
            }
            return image.cgImage(forProposedRect:nil,context:nil,hints:nil)!
        }
        func frozen(_ id:CGDirectDisplayID,_ frame:NSRect,_ cg:CGImage) -> FrozenFrame {
            FrozenFrame(displayID:id,frame:frame,image:NSImage(pixelImage:cg),cgImage:cg)
        }
        func isRed(_ image:NSImage?,_ x:Int,_ y:Int) -> Bool {
            guard let image,let rep = NSBitmapImageRep(data:image.png!),let c = rep.colorAt(x:x,y:y)?.usingColorSpace(.deviceRGB) else {return false}
            return c.redComponent > 0.7 && c.greenComponent < 0.3 && c.blueComponent < 0.3
        }
        let demoCG = demo.cgImage(forProposedRect:nil,context:nil,hints:nil)!
        let frozenLeft = FrozenFrame(displayID:1,frame:NSRect(x:0,y:0,width:600,height:380),image:demo,cgImage:demoCG)
        let frozenRight = FrozenFrame(displayID:2,frame:NSRect(x:600,y:0,width:600,height:380),image:demo,cgImage:demoCG)
        let frozenCrop = FrozenCapture.crop([frozenLeft],rect:NSRect(x:50,y:50,width:100,height:60))
        check(frozenCrop?.pixelSize == CGSize(width:200,height:120),"Frozen crop keeps native Retina pixels")
        let frozenAcross = FrozenCapture.crop([frozenLeft,frozenRight],rect:NSRect(x:550,y:100,width:100,height:100))
        check(frozenAcross?.pixelSize == CGSize(width:200,height:200),"Frozen crop composites across displays")
        let marker = Renderer.bitmap(size:CGSize(width:100,height:100)) {
            NSColor.red.setFill(); NSBezierPath(rect:CGRect(x:0,y:0,width:100,height:50)).fill()
            NSColor.blue.setFill(); NSBezierPath(rect:CGRect(x:0,y:50,width:100,height:50)).fill()
        }
        let markerFrame = FrozenFrame(displayID:1,frame:NSRect(x:0,y:0,width:50,height:50),image:marker,cgImage:marker.cgImage(forProposedRect:nil,context:nil,hints:nil)!)
        let bottomHalf = FrozenCapture.crop([markerFrame],rect:NSRect(x:0,y:0,width:50,height:25))!
        let bottomColor = NSBitmapImageRep(data:bottomHalf.png!)!.colorAt(x:10,y:10)!.usingColorSpace(.deviceRGB)!
        check(bottomColor.blueComponent > 0.5 && bottomColor.redComponent < 0.5,"Frozen crop maps NSScreen coordinates to image pixels")
        // Main 2x display: middle selection must crop the middle content at 3024x1964.
        let mainCG = markerImage(CGSize(width:3024,height:1964),CGRect(x:1500,y:1000,width:100,height:100))
        let mainImage = NSImage(pixelImage:mainCG)
        check(mainImage.pixelSize == CGSize(width:3024,height:1964),"Frozen NSImage keeps CG pixel size on Retina")
        let mainFrame = frozen(1,NSRect(x:0,y:0,width:1512,height:982),mainCG)
        let mainCrop = FrozenCapture.crop([mainFrame],rect:NSRect(x:750,y:432,width:100,height:100))
        check(mainCrop?.pixelSize == CGSize(width:200,height:200),"Main display crop is native 2x pixels")
        check(isRed(mainCrop,50,150),"Main display middle selection crops middle content")
        // Regression: NSImage(cgImage:size:) reports 2x pixelsWide on Retina; scale must use CGImage.
        let oneXCG = markerImage(CGSize(width:1512,height:982),CGRect(x:756,y:491,width:50,height:50))
        let oneXFrame = FrozenFrame(displayID:1,frame:NSRect(x:0,y:0,width:1512,height:982),image:NSImage(cgImage:oneXCG,size:NSSize(width:1512,height:982)),cgImage:oneXCG)
        check(oneXFrame.scale == 1,"Frozen scale follows CGImage pixels, not NSImage snapshot size")
        check(isRed(FrozenCapture.crop([oneXFrame],rect:NSRect(x:750,y:430,width:100,height:100)),20,50),"1x frozen frame keeps the selected region")
        // User layout: external 2x display left of and below main, top edge above main's top.
        let externalCG = markerImage(CGSize(width:6016,height:3384),CGRect(x:2000,y:1000,width:100,height:100))
        let externalFrame = frozen(3,NSRect(x:-3008,y:-669,width:3008,height:1692),externalCG)
        let externalCrop = FrozenCapture.crop([externalFrame],rect:NSRect(x:-2033,y:448,width:100,height:100))
        check(externalCrop?.pixelSize == CGSize(width:200,height:200),"External 2x display crop is native pixels")
        check(isRed(externalCrop,100,100),"External display below-left maps the selection correctly")
        let aboveFrame = frozen(2,NSRect(x:0,y:982,width:1512,height:982),mainCG)
        check(isRed(FrozenCapture.crop([aboveFrame],rect:NSRect(x:725,y:1389,width:100,height:100)),100,100),"Display above main maps the selection correctly")
        // Window detection setting persistence and default
        let detectSuite = "qingshot.window-detect.self-test"
        let detectDefaults = UserDefaults(suiteName:detectSuite)!
        detectDefaults.removePersistentDomain(forName:detectSuite)
        check(WindowDetection.isEnabled(in:detectDefaults) == true,"Window detection defaults to enabled")
        WindowDetection.setEnabled(false,in:detectDefaults)
        check(WindowDetection.isEnabled(in:detectDefaults) == false,"Window detection disabled state persists")
        WindowDetection.setEnabled(true,in:detectDefaults)
        check(WindowDetection.isEnabled(in:detectDefaults) == true,"Window detection enabled state persists")
        detectDefaults.removePersistentDomain(forName:detectSuite)
        // Window detection coordinate conversion: main 2x display (0,0,1512,982)
        let mainHeight:CGFloat = 982
        let mainScreenRect = NSRect(x:0,y:0,width:1512,height:982)
        let mainImageSize = CGSize(width:3024,height:1964)
        let mainWindowCG = CGRect(x:100,y:50,width:800,height:600)
        check(WindowDetection.cgRectToAppKitGlobal(mainWindowCG,mainDisplayHeight:mainHeight) == NSRect(x:100,y:332,width:800,height:600),"CG rect converts to AppKit global on main display")
        let mainViewRect = WindowDetection.cgRectToOverlayView(mainWindowCG,screenFrame:mainScreenRect,mainDisplayHeight:mainHeight)
        check(mainViewRect == NSRect(x:100,y:50,width:800,height:600),"CG rect converts to flipped overlay view on main display")
        check(WindowDetection.overlayViewRectToAppKitGlobal(mainViewRect,screenFrame:mainScreenRect) == NSRect(x:100,y:332,width:800,height:600),"Overlay view rect round-trips to AppKit global on main display")
        check(WindowDetection.overlayViewRectToImagePixels(mainViewRect,scale:2,imageSize:mainImageSize) == CGRect(x:200,y:100,width:1600,height:1200),"Main display 2x overlay rect converts to image pixels")
        check(WindowDetection.overlayViewPointToCG(NSPoint(x:150,y:80),screenFrame:mainScreenRect,mainDisplayHeight:mainHeight) == CGPoint(x:150,y:80),"Main display view point converts to CG global")
        // Window detection coordinate conversion: external 2x display at (-3008,-669,3008,1692)
        let dellScreenRect = NSRect(x:-3008,y:-669,width:3008,height:1692)
        let dellImageSize = CGSize(width:6016,height:3384)
        // Dell top-left in CG is (-3008, 982 - 1023) = (-3008, -41).
        // Marker in externalCG is at pixels (2000,1000,100,100) => view points (1000,500,50,50) => CG (-2008,459,50,50).
        let dellMarkerCG = CGRect(x:-2008,y:459,width:50,height:50)
        let dellMarkerView = WindowDetection.cgRectToOverlayView(dellMarkerCG,screenFrame:dellScreenRect,mainDisplayHeight:mainHeight)
        check(dellMarkerView == NSRect(x:1000,y:500,width:50,height:50),"CG rect converts to overlay view on negative-coordinate external display")
        let dellMarkerPixels = WindowDetection.overlayViewRectToImagePixels(dellMarkerView,scale:2,imageSize:dellImageSize)
        check(dellMarkerPixels == CGRect(x:2000,y:1000,width:100,height:100),"External 2x overlay rect converts to image pixels")
        let dellMarkerGlobal = WindowDetection.overlayViewRectToAppKitGlobal(dellMarkerView,screenFrame:dellScreenRect)
        check(dellMarkerGlobal == NSRect(x:-2008,y:473,width:50,height:50),"External overlay rect converts to AppKit global")
        check(isRed(FrozenCapture.crop([externalFrame],rect:dellMarkerGlobal),50,50),"Detected external window crops exact 2x marker pixels")
        // Window near bottom of external display (negative AppKit Y)
        let dellBottomCG = CGRect(x:-2958,y:1359,width:300,height:200)
        check(WindowDetection.cgRectToAppKitGlobal(dellBottomCG,mainDisplayHeight:mainHeight) == NSRect(x:-2958,y:-577,width:300,height:200),"Negative AppKit Y window converts accurately on external display")
        let dellBottomView = WindowDetection.cgRectToOverlayView(dellBottomCG,screenFrame:dellScreenRect,mainDisplayHeight:mainHeight)
        check(dellBottomView == NSRect(x:50,y:1400,width:300,height:200),"Bottom external window maps to flipped view coordinates")
        check(WindowDetection.overlayViewRectToImagePixels(dellBottomView,scale:2,imageSize:dellImageSize) == CGRect(x:100,y:2800,width:600,height:400),"Bottom external window maps to 2x image pixels")
        // Hit testing: front-to-back priority, filtering invalid windows, spanning clip, and display fallback
        let ownPID:pid_t = 9999
        let ownWinID:CGWindowID = 500
        let rawCandidates:[WindowCandidate] = [
            WindowCandidate(id:1,ownerPID:ownPID,layer:0,alpha:1,bounds:CGRect(x:0,y:0,width:600,height:600),owner:"QingShot"),
            WindowCandidate(id:ownWinID,ownerPID:1234,layer:0,alpha:1,bounds:CGRect(x:0,y:0,width:600,height:600),owner:"OwnWindowID"),
            WindowCandidate(id:2,ownerPID:1234,layer:25,alpha:1,bounds:CGRect(x:0,y:0,width:600,height:600),owner:"MenuBar"),
            WindowCandidate(id:3,ownerPID:1234,layer:0,alpha:0,bounds:CGRect(x:0,y:0,width:600,height:600),owner:"Invisible"),
            WindowCandidate(id:4,ownerPID:1234,layer:0,alpha:1,bounds:CGRect(x:190,y:190,width:19,height:100),owner:"TooNarrow"),
            WindowCandidate(id:5,ownerPID:1234,layer:0,alpha:1,bounds:CGRect(x:190,y:190,width:100,height:15),owner:"TooShort"),
            WindowCandidate(id:6,ownerPID:1234,layer:0,alpha:1,bounds:CGRect(x:0,y:0,width:600,height:600),owner:"OffScreen",isOnScreen:false),
            WindowCandidate(id:101,ownerPID:2000,layer:0,alpha:1,bounds:CGRect(x:100,y:100,width:400,height:300),owner:"FrontApp",title:"Front"),
            WindowCandidate(id:102,ownerPID:2001,layer:0,alpha:1,bounds:CGRect(x:50,y:50,width:600,height:500),owner:"BackApp",title:"Back"),
            WindowCandidate(id:103,ownerPID:2002,layer:0,alpha:1,bounds:CGRect(x:-400,y:100,width:800,height:600),owner:"SpanningApp",title:"Span"),
            WindowCandidate(id:104,ownerPID:2003,layer:0,alpha:1,bounds:dellMarkerCG,owner:"DellApp",title:"Dell")
        ]
        let hitFront = WindowDetection.hitTest(cgPoint:CGPoint(x:200,y:200),candidates:rawCandidates,excludingPID:ownPID,excludingWindowIDs:[ownWinID],screenFrame:mainScreenRect,mainDisplayHeight:mainHeight,scale:2,imageSize:mainImageSize)
        check(hitFront.window?.id == 101 && hitFront.viewRect == NSRect(x:100,y:100,width:400,height:300) && hitFront.pixelRect == CGRect(x:200,y:200,width:800,height:600),"Hit test picks front-most valid window and skips invalid windows")
        let hitBack = WindowDetection.hitTest(cgPoint:CGPoint(x:75,y:75),candidates:rawCandidates,excludingPID:ownPID,excludingWindowIDs:[ownWinID],screenFrame:mainScreenRect,mainDisplayHeight:mainHeight,scale:2,imageSize:mainImageSize)
        check(hitBack.window?.id == 102,"Hit test falls through to behind window when front does not contain point")
        let hitMainFallback = WindowDetection.hitTest(cgPoint:CGPoint(x:1400,y:900),candidates:rawCandidates,excludingPID:ownPID,excludingWindowIDs:[ownWinID],screenFrame:mainScreenRect,mainDisplayHeight:mainHeight,scale:2,imageSize:mainImageSize)
        check(hitMainFallback.window == nil && hitMainFallback.viewRect == NSRect(x:0,y:0,width:1512,height:982) && hitMainFallback.globalRect == mainScreenRect && hitMainFallback.pixelRect == CGRect(x:0,y:0,width:3024,height:1964),"Hit test falls back to full main display when outside all windows")
        let dellEmptyCG = WindowDetection.overlayViewPointToCG(NSPoint(x:100,y:100),screenFrame:dellScreenRect,mainDisplayHeight:mainHeight)
        let hitDellFallback = WindowDetection.hitTest(cgPoint:dellEmptyCG,candidates:rawCandidates,excludingPID:ownPID,excludingWindowIDs:[ownWinID],screenFrame:dellScreenRect,mainDisplayHeight:mainHeight,scale:2,imageSize:dellImageSize)
        check(hitDellFallback.window == nil && hitDellFallback.viewRect == NSRect(x:0,y:0,width:3008,height:1692) && hitDellFallback.globalRect == dellScreenRect && hitDellFallback.pixelRect == CGRect(x:0,y:0,width:6016,height:3384),"Hit test falls back to full external display when outside all windows")
        let dellSpanPoint = WindowDetection.overlayViewPointToCG(NSPoint(x:2900,y:200),screenFrame:dellScreenRect,mainDisplayHeight:mainHeight)
        let hitSpanOnDell = WindowDetection.hitTest(cgPoint:dellSpanPoint,candidates:rawCandidates,excludingPID:ownPID,excludingWindowIDs:[ownWinID],screenFrame:dellScreenRect,mainDisplayHeight:mainHeight,scale:2,imageSize:dellImageSize)
        check(hitSpanOnDell.window?.id == 103 && hitSpanOnDell.viewRect == NSRect(x:2608,y:141,width:400,height:600) && hitSpanOnDell.globalRect == NSRect(x:-400,y:282,width:400,height:600) && hitSpanOnDell.pixelRect == CGRect(x:5216,y:282,width:800,height:1200),"Spanning window clips highlight and selection to external display")
        let hitSpanOnMain = WindowDetection.hitTest(cgPoint:CGPoint(x:200,y:600),candidates:rawCandidates,excludingPID:ownPID,excludingWindowIDs:[ownWinID],screenFrame:mainScreenRect,mainDisplayHeight:mainHeight,scale:2,imageSize:mainImageSize)
        check(hitSpanOnMain.window?.id == 103 && hitSpanOnMain.viewRect == NSRect(x:0,y:100,width:400,height:600) && hitSpanOnMain.globalRect == NSRect(x:0,y:282,width:400,height:600) && hitSpanOnMain.pixelRect == CGRect(x:0,y:200,width:800,height:1200),"Spanning window clips highlight and selection to main display")
        let dellWindowPoint = WindowDetection.overlayViewPointToCG(NSPoint(x:1025,y:525),screenFrame:dellScreenRect,mainDisplayHeight:mainHeight)
        let hitDellWindow = WindowDetection.hitTest(cgPoint:dellWindowPoint,candidates:rawCandidates,excludingPID:ownPID,excludingWindowIDs:[ownWinID],screenFrame:dellScreenRect,mainDisplayHeight:mainHeight,scale:2,imageSize:dellImageSize)
        check(hitDellWindow.window?.id == 104 && hitDellWindow.pixelRect == CGRect(x:2000,y:1000,width:100,height:100),"Hit test matches window on negative-coordinate external display")
        // Independent single-window capture resolution & fallback tests (stubbed, no ScreenCaptureKit calls)
        final class StubWindowCapturer: WindowImageCapturing, @unchecked Sendable {
            enum Mode { case image(NSImage), missing, empty, fail }
            let mode:Mode
            private let lock = NSLock()
            private var ids:[CGWindowID] = []
            var calledIDs:[CGWindowID] { lock.withLock { ids } }
            init(_ mode:Mode) { self.mode = mode }
            func captureWindow(id:CGWindowID) async throws -> NSImage? {
                lock.withLock { ids.append(id) }
                switch mode {
                case .image(let img): return img
                case .missing: return nil
                case .empty: return NSImage(size:.zero)
                case .fail: throw CocoaError(.fileReadUnknown)
                }
            }
        }
        func resolveSync(_ selection:CaptureSelection,_ frames:[FrozenFrame],_ capturer:StubWindowCapturer) -> ResolvedCapture? {
            let sem = DispatchSemaphore(value:0)
            var output:ResolvedCapture?
            Task.detached {
                output = await CaptureImageResolver.resolve(selection:selection,frames:frames,windowCapturer:capturer)
                sem.signal()
            }
            sem.wait()
            return output
        }
        func isGreen(_ image:NSImage?,_ x:Int,_ y:Int) -> Bool {
            guard let image,let rep = NSBitmapImageRep(data:image.png!),let c = rep.colorAt(x:x,y:y)?.usingColorSpace(.deviceRGB) else {return false}
            return c.greenComponent > 0.6 && c.redComponent < 0.3 && c.blueComponent < 0.3 && c.alphaComponent > 0.9
        }
        func isTransparent(_ image:NSImage?,_ x:Int,_ y:Int) -> Bool {
            guard let image,let rep = NSBitmapImageRep(data:image.png!),let c = rep.colorAt(x:x,y:y)?.usingColorSpace(.deviceRGB) else {return false}
            return c.alphaComponent < 0.05
        }
        // Frozen main display has a red overlapping panel covering (750,432,100,100) (pixels 1500,1000,100,100)
        // Independent window capture returns a clean green window with transparent rounded corners
        let cleanWindowImage = Renderer.bitmap(size:CGSize(width:200,height:200)) {
            NSColor.green.setFill()
            NSBezierPath(roundedRect:CGRect(x:0,y:0,width:200,height:200),xRadius:24,yRadius:24).fill()
        }
        let clickedWindowSelection = CaptureSelection(rect:NSRect(x:750,y:432,width:100,height:100),windowID:101,unclippedWindowRect:NSRect(x:750,y:432,width:100,height:100))
        let successStub = StubWindowCapturer(.image(cleanWindowImage))
        let resolvedSuccess = resolveSync(clickedWindowSelection,[mainFrame],successStub)
        check(resolvedSuccess?.usedIndependentWindow == true && successStub.calledIDs == [101],"Clicked detected window uses independent window capturer")
        check(isGreen(resolvedSuccess?.image,50,150),"Independent window image excludes overlapping panel from frozen frame")
        check(isTransparent(resolvedSuccess?.image,1,1),"Independent window image preserves transparent rounded corner alpha")
        let missingStub = StubWindowCapturer(.missing)
        let resolvedMissing = resolveSync(clickedWindowSelection,[mainFrame],missingStub)
        check(resolvedMissing?.usedIndependentWindow == false && isRed(resolvedMissing?.image,50,150),"Missing SCWindow falls back to frozen frame crop")
        let errorStub = StubWindowCapturer(.fail)
        let resolvedError = resolveSync(clickedWindowSelection,[mainFrame],errorStub)
        check(resolvedError?.usedIndependentWindow == false && isRed(resolvedError?.image,50,150),"Independent capture error falls back to frozen frame crop")
        let emptyStub = StubWindowCapturer(.empty)
        let resolvedEmpty = resolveSync(clickedWindowSelection,[mainFrame],emptyStub)
        check(resolvedEmpty?.usedIndependentWindow == false && isRed(resolvedEmpty?.image,50,150),"Empty independent window image falls back to frozen frame crop")
        let dragStub = StubWindowCapturer(.image(cleanWindowImage))
        let dragSelection = CaptureSelection(rect:NSRect(x:750,y:432,width:100,height:100))
        let resolvedDrag = resolveSync(dragSelection,[mainFrame],dragStub)
        check(resolvedDrag?.usedIndependentWindow == false && dragStub.calledIDs.isEmpty && isRed(resolvedDrag?.image,50,150),"Manual drag uses frozen frame crop without calling window capturer")
        let displayFallbackStub = StubWindowCapturer(.image(cleanWindowImage))
        let displaySelection = CaptureSelection(rect:mainScreenRect)
        let resolvedDisplay = resolveSync(displaySelection,[mainFrame],displayFallbackStub)
        check(resolvedDisplay?.usedIndependentWindow == false && displayFallbackStub.calledIDs.isEmpty && resolvedDisplay?.image.pixelSize == mainImageSize,"Display fallback uses full frozen display without calling window capturer")
        // Spanning window independent image clips cleanly to the active display's selection rect
        let spanningIndependent = Renderer.bitmap(size:CGSize(width:1600,height:1200)) {
            NSColor.blue.setFill(); NSBezierPath(rect:CGRect(x:0,y:0,width:800,height:1200)).fill()
            NSColor.green.setFill(); NSBezierPath(rect:CGRect(x:800,y:0,width:800,height:1200)).fill()
        }
        let spanningStub = StubWindowCapturer(.image(spanningIndependent))
        let spanningSelection = CaptureSelection(rect:NSRect(x:0,y:282,width:400,height:600),windowID:103,unclippedWindowRect:NSRect(x:-400,y:282,width:800,height:600))
        let resolvedSpan = resolveSync(spanningSelection,[mainFrame],spanningStub)
        check(resolvedSpan?.usedIndependentWindow == true && resolvedSpan?.image.pixelSize == CGSize(width:800,height:1200) && isGreen(resolvedSpan?.image,400,600),"Spanning independent window clips cleanly to active display portion")
        let joined = Renderer.stitch([demo,demo],overlap:60)!
        check(joined.pixelSize == CGSize(width:1200,height:1460),"Vertical stitch and overlap")
        // Stage 2: OCR language persistence, preference reset, and RecentCaptureStore limits
        let ocrSuite = "qingshot.stage2.self-test"
        let stage2Defaults = UserDefaults(suiteName:ocrSuite)!
        stage2Defaults.removePersistentDomain(forName:ocrSuite)
        check(OCRLanguage.stored(in:stage2Defaults) == .auto,"OCR language defaults to auto")
        OCRLanguage.save(.japanese,in:stage2Defaults)
        check(OCRLanguage.stored(in:stage2Defaults) == .japanese && OCRLanguage.japanese.recognitionLanguages.first == "ja-JP","OCR language persists and maps Vision language codes")
        stage2Defaults.set(AppAppearance.dark.rawValue,forKey:AppAppearance.defaultsKey)
        PostCaptureMode.save(.inline,in:stage2Defaults)
        WindowDetection.setEnabled(false,in:stage2Defaults)
        PreferencesStore.resetStoredPreferences(in:stage2Defaults)
        check(AppAppearance.stored(in:stage2Defaults) == .system && PostCaptureMode.stored(in:stage2Defaults) == .editor && WindowDetection.isEnabled(in:stage2Defaults) == true && OCRLanguage.stored(in:stage2Defaults) == .auto,"Reset stored preferences restores all defaults")
        stage2Defaults.removePersistentDomain(forName:ocrSuite)
        let recentDir = FileManager.default.temporaryDirectory.appendingPathComponent("qingshot-recent-test-\(UUID().uuidString)",isDirectory:true)
        defer { try? FileManager.default.removeItem(at:recentDir) }
        let tiny1 = Renderer.bitmap(size:CGSize(width:80,height:60)) { NSColor.red.setFill(); NSBezierPath(rect:CGRect(x:0,y:0,width:80,height:60)).fill() }
        let tiny2 = Renderer.bitmap(size:CGSize(width:100,height:80)) { NSColor.blue.setFill(); NSBezierPath(rect:CGRect(x:0,y:0,width:100,height:80)).fill() }
        let tiny3 = Renderer.bitmap(size:CGSize(width:120,height:90)) { NSColor.green.setFill(); NSBezierPath(rect:CGRect(x:0,y:0,width:120,height:90)).fill() }
        let recentStore = RecentCaptureStore(baseURL:recentDir,maxCount:2,maxTotalBytes:10_000_000)
        let r1 = recentStore.add(image:tiny1,name:"one")
        let r2 = recentStore.add(image:tiny2,name:"two")
        let r3 = recentStore.add(image:tiny3,name:"three")
        check(recentStore.items.count == 2 && recentStore.items.first?.id == r3?.id && recentStore.items.last?.id == r2?.id,"RecentCaptureStore keeps newest items up to maxCount")
        check(r1 != nil && !FileManager.default.fileExists(atPath:r1!.imageURL.path),"RecentCaptureStore evicts oldest image file from disk")
        check(r3 != nil && FileManager.default.fileExists(atPath:r3!.thumbURL.path) && r3!.pixelWidth == 120 && r3!.pixelHeight == 90,"RecentCaptureStore writes thumbnail and pixel metadata")
        let reloadedRecent = RecentCaptureStore(baseURL:recentDir,maxCount:2,maxTotalBytes:10_000_000)
        check(reloadedRecent.items.count == 2 && reloadedRecent.items.first?.name == "three","RecentCaptureStore reloads index from disk")
        reloadedRecent.clearAll()
        check(reloadedRecent.items.isEmpty && !FileManager.default.fileExists(atPath:r3!.imageURL.path),"RecentCaptureStore clearAll removes all items and files")
        // Non-destructive legacy History/ migration test
        let legacyDir = FileManager.default.temporaryDirectory.appendingPathComponent("qingshot-legacy-history-\(UUID().uuidString)",isDirectory:true)
        let migratedDir = FileManager.default.temporaryDirectory.appendingPathComponent("qingshot-migrated-recent-\(UUID().uuidString)",isDirectory:true)
        let migSuite = "qingshot.migration.self-test"
        let migDefaults = UserDefaults(suiteName:migSuite)!
        migDefaults.removePersistentDomain(forName:migSuite)
        defer {
            try? FileManager.default.removeItem(at:legacyDir)
            try? FileManager.default.removeItem(at:migratedDir)
            migDefaults.removePersistentDomain(forName:migSuite)
        }
        try? FileManager.default.createDirectory(at:legacyDir,withIntermediateDirectories:true)
        let legacyFile = legacyDir.appendingPathComponent("2026-01-01T10-00-00Z-abc123.png")
        try? tiny1.png?.write(to:legacyFile,options:.atomic)
        let migStore = RecentCaptureStore(baseURL:migratedDir,maxCount:30,maxTotalBytes:10_000_000,legacyHistoryURL:legacyDir,migrationDefaults:migDefaults)
        check(migStore.items.count == 1 && migStore.items.first?.pixelWidth == 80 && FileManager.default.fileExists(atPath:legacyFile.path),"Legacy History migrates into Recent without deleting original files")
        migStore.migrateLegacyHistoryIfNeeded(from:legacyDir,defaults:migDefaults)
        check(migStore.items.count == 1,"Legacy History migration is idempotent")
        check(MarkTool.pen.icon == "scribble.variable","Pen tool uses clear scribble icon")
        // Stage 3: Pure-function vertical scroll overlap detection & stitching tests
        let tallDoc = Renderer.bitmap(size:CGSize(width:300,height:900)) {
            let palette:[UInt32] = [0x1F2937,0x374151,0x0D8A72,0x2563EB,0x7C3AED,0xDB2777,0xEA580C,0xCA8A04,0x16A34A]
            for i in 0..<18 {
                let y = CGFloat(i * 50)
                NSColor(hex:palette[i % palette.count]).setFill()
                NSBezierPath(rect:CGRect(x:0,y:y,width:300,height:50)).fill()
                // Unique horizontal pattern per band so every row has distinct texture
                NSColor.white.withAlphaComponent(0.85).setFill()
                NSBezierPath(rect:CGRect(x:CGFloat(14 + (i * 19) % 180),y:y + 12,width:80,height:10)).fill()
                ("ROW-\(i)-BAND-\(i * 7)" as NSString).draw(
                    at:CGPoint(x:20,y:y + 24),
                    withAttributes:[.font:NSFont.monospacedSystemFont(ofSize:14,weight:.bold),.foregroundColor:NSColor.white]
                )
            }
        }
        let tallCG = tallDoc.cgImage(forProposedRect:nil,context:nil,hints:nil)!
        let frame0 = tallCG.cropping(to:CGRect(x:0,y:0,width:300,height:360))!
        let frame1 = tallCG.cropping(to:CGRect(x:0,y:120,width:300,height:360))!
        let frame2 = tallCG.cropping(to:CGRect(x:0,y:260,width:300,height:360))!
        let frame3 = tallCG.cropping(to:CGRect(x:0,y:420,width:300,height:360))!
        check(ScrollStitchEngine.detectOverlap(previous:frame0,next:frame0,ignoreFixedMargins:false) == .unchanged,"ScrollStitchEngine detects unchanged frame")
        let match01 = ScrollStitchEngine.detectOverlap(previous:frame0,next:frame1,ignoreFixedMargins:false)
        if case .matched(let shift,_,_,_) = match01 {
            check(abs(shift - 120) <= 1,"ScrollStitchEngine detects exact plain downward scroll shift (\(shift))")
        } else {
            check(false,"ScrollStitchEngine detects exact plain downward scroll shift")
        }
        let seq = ScrollStitchEngine.stitchSequence([frame0,frame0,frame1,frame2,frame3],ignoreFixedMargins:false)
        check(seq != nil && seq!.stitchedCount == 4 && abs(seq!.image.height - 780) <= 3,"ScrollStitchEngine stitches multi-frame sequence to expected height")
        // Sticky header (40px) + sticky footer (30px) test
        func makeStickyFrame(scrollOffset:Int) -> CGImage {
            let img = Renderer.bitmap(size:CGSize(width:300,height:360)) {
                // Draw scrollable middle from tallDoc
                if let slice = tallCG.cropping(to:CGRect(x:0,y:scrollOffset,width:300,height:290)) {
                    Renderer.drawImage(NSImage(pixelImage:slice),in:CGRect(x:0,y:40,width:300,height:290))
                }
                // Sticky top header (40px)
                NSColor(hex:0x111827).setFill()
                NSBezierPath(rect:CGRect(x:0,y:0,width:300,height:40)).fill()
                ("STICKY HEADER" as NSString).draw(at:CGPoint(x:16,y:10),withAttributes:[.font:NSFont.boldSystemFont(ofSize:14),.foregroundColor:NSColor.white])
                // Sticky bottom footer (30px)
                NSColor(hex:0x0F172A).setFill()
                NSBezierPath(rect:CGRect(x:0,y:330,width:300,height:30)).fill()
                ("STICKY FOOTER" as NSString).draw(at:CGPoint(x:16,y:337),withAttributes:[.font:NSFont.boldSystemFont(ofSize:12),.foregroundColor:NSColor.lightGray])
            }
            return img.cgImage(forProposedRect:nil,context:nil,hints:nil)!
        }
        let sticky0 = makeStickyFrame(scrollOffset:0)
        let sticky1 = makeStickyFrame(scrollOffset:110)
        let sticky2 = makeStickyFrame(scrollOffset:230)
        let stickyMatch = ScrollStitchEngine.detectOverlap(previous:sticky0,next:sticky1,ignoreFixedMargins:true)
        if case .matched(let shift,let topF,let botF,_) = stickyMatch {
            check(abs(shift - 110) <= 1 && topF >= 35 && botF >= 25,"ScrollStitchEngine detects scroll shift while ignoring sticky header/footer (shift=\(shift), top=\(topF), bot=\(botF))")
        } else {
            check(false,"ScrollStitchEngine detects scroll shift while ignoring sticky header/footer")
        }
        let stickySeq = ScrollStitchEngine.stitchSequence([sticky0,sticky1,sticky2],ignoreFixedMargins:true)
        check(stickySeq != nil && stickySeq!.stitchedCount == 3 && abs(stickySeq!.image.height - 590) <= 4,"ScrollStitchEngine stitches sticky-chrome frames without duplicating bars")
        // Stage 4: Recording directory preference default, persistence, and reset
        let recSuite = "qingshot.stage4.self-test"
        let recDefaults = UserDefaults(suiteName:recSuite)!
        recDefaults.removePersistentDomain(forName:recSuite)
        defer { recDefaults.removePersistentDomain(forName:recSuite) }
        let recPrefs = PreferencesStore(defaults:recDefaults)
        check(recPrefs.recordingDirectoryPath.isEmpty && recPrefs.recordingDirectoryURL == PreferencesStore.defaultRecordingDirectory,"Recording directory defaults to Movies")
        recPrefs.recordingDirectoryPath = FileManager.default.temporaryDirectory.path
        check(PreferencesStore(defaults:recDefaults).recordingDirectoryPath == FileManager.default.temporaryDirectory.path,"Custom recording directory persists")
        PreferencesStore.resetStoredPreferences(in:recDefaults)
        check(PreferencesStore(defaults:recDefaults).recordingDirectoryPath.isEmpty,"Reset stored preferences restores default recording directory")
        let popoverCtrl = MenuBarPopoverController()
        check(!popoverCtrl.isShown,"MenuBarPopoverController starts closed")
        popoverCtrl.close()
        popoverCtrl.close()
        check(!popoverCtrl.isShown,"MenuBarPopoverController close is idempotent")
        let request = VNRecognizeTextRequest();request.recognitionLevel = .accurate;request.recognitionLanguages = ["en-US","zh-Hans"]
        do {try VNImageRequestHandler(cgImage:demo.cgImage(forProposedRect:nil,context:nil,hints:nil)!,options:[:]).perform([request]);let text = (request.results ?? []).compactMap {$0.topCandidates(1).first?.string}.joined(separator:" ");check(text.contains("Capture") || text.contains("QING"),"Rendered image orientation and local OCR")} catch {check(false,"OCR: \(error)")}
        let dir = URL(fileURLWithPath:ProcessInfo.processInfo.environment["QINGSHOT_TEST_OUTPUT"] ?? NSTemporaryDirectory()).appendingPathComponent("qingshot-validation",isDirectory:true)
        try? FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        try? demo.png?.write(to:dir.appendingPathComponent("demo.png"));try? backdrop.png?.write(to:dir.appendingPathComponent("backdrop.png"));try? rendered.png?.write(to:dir.appendingPathComponent("redacted.png"))
        print("Artifacts: \(dir.path)");exit(failures == 0 ? 0 : 1)
    }
}
