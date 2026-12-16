import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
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
        // Watermark Stage 1: Tokens, defaults, Codable, pure geometry, and rendering smoke tests
        let fixedTZ = TimeZone(secondsFromGMT: 8 * 3600)!
        var fixedComps = DateComponents()
        fixedComps.year = 2026; fixedComps.month = 12; fixedComps.day = 7; fixedComps.hour = 9; fixedComps.minute = 5
        let fixedCal = { var c = Calendar(identifier: .gregorian); c.timeZone = fixedTZ; return c }()
        let fixedDate = fixedCal.date(from: fixedComps)!
        let resolvedTokens = WatermarkLayout.resolveTokens(in: "Draft {date} / {time} / {datetime}", now: fixedDate, timeZone: fixedTZ)
        check(resolvedTokens == "Draft 2026-12-07 / 09:05 / 2026-12-07 09:05", "Watermark date/time tokens resolve deterministically")
        let defaultWM = WatermarkSettings()
        check(defaultWM.autoApply == true && defaultWM.colorMode == .auto && defaultWM.text.isEmpty && defaultWM.isEffectivelyEmpty(hasAvailableLogo: false), "WatermarkSettings defaults to autoApply=true, colorMode=.auto, and empty content")
        let whitespaceWM = WatermarkSettings(text: "   \n\t  ")
        check(whitespaceWM.isEffectivelyEmpty(hasAvailableLogo: false) && !whitespaceWM.isEffectivelyEmpty(hasAvailableLogo: true), "Watermark isEffectivelyEmpty treats whitespace-only text as empty unless logo exists")
        let customWM = WatermarkSettings(autoApply: false, text: "Internal {date}", logoFileName: "logo.png", logoScale: 0.2, mode: .tiled, position: .topLeft, margin: 0.05, opacity: 0.35, fontScale: 0.05, colorMode: .manual, colorHex: 0x0D8A72, shadow: false, tileAngle: -45, tileSpacing: 1.5)
        let roundTrippedWM = try? JSONDecoder().decode(WatermarkSettings.self, from: JSONEncoder().encode(customWM))
        check(roundTrippedWM == customWM && roundTrippedWM?.colorMode == .manual, "WatermarkSettings Codable round-trip preserves all fields including colorMode")
        // Legacy JSON without colorMode field decodes to .auto
        let legacyJSON = #"{"autoApply":true,"text":"Legacy","logoScale":0.14,"mode":"single","position":"bottomRight","margin":0.02,"opacity":0.4,"fontScale":0.035,"colorHex":16777215,"shadow":true,"tileAngle":-30,"tileSpacing":1.2}"#.data(using: .utf8)!
        let decodedLegacyWM = try? JSONDecoder().decode(WatermarkSettings.self, from: legacyJSON)
        check(decodedLegacyWM?.colorMode == .auto && decodedLegacyWM?.text == "Legacy", "WatermarkSettings decodes legacy JSON without colorMode as .auto")
        // Nine-grid placement & edge clamp
        let canvas9 = CGSize(width: 1000, height: 600)
        let unit9 = CGSize(width: 120, height: 40)
        let margin9: CGFloat = 20
        let expectedOrigins: [WatermarkPosition: CGPoint] = [
            .topLeft: CGPoint(x: 20, y: 20),
            .top: CGPoint(x: 440, y: 20),
            .topRight: CGPoint(x: 860, y: 20),
            .left: CGPoint(x: 20, y: 280),
            .center: CGPoint(x: 440, y: 280),
            .right: CGPoint(x: 860, y: 280),
            .bottomLeft: CGPoint(x: 20, y: 540),
            .bottom: CGPoint(x: 440, y: 540),
            .bottomRight: CGPoint(x: 860, y: 540)
        ]
        let allNineOK = WatermarkPosition.allCases.allSatisfy { pos in
            let rect = WatermarkLayout.singleUnitFrame(canvasSize: canvas9, unitSize: unit9, position: pos, margin: margin9)
            return rect.origin == expectedOrigins[pos] && rect.size == unit9
        }
        check(allNineOK, "Watermark nine-grid positioning places all 9 positions accurately")
        let clampedRect = WatermarkLayout.singleUnitFrame(canvasSize: CGSize(width: 80, height: 50), unitSize: CGSize(width: 120, height: 40), position: .bottomRight, margin: 30)
        check(clampedRect.minX >= 0 && clampedRect.minY >= 0 && clampedRect.maxX <= 80 && clampedRect.maxY <= 50, "Watermark singleUnitFrame clamps within small canvas bounds")
        // Shortest-side scaling & clamping on tiny and super-tall stitched canvases
        let tallSize = CGSize(width: 800, height: 20000)
        let tallFont = WatermarkLayout.resolvedFontSize(canvasSize: tallSize, fontScale: 0.035)
        check(abs(tallFont - 28) < 0.01, "Watermark font scales by shortest side on super-tall stitched image")
        check(WatermarkLayout.resolvedFontSize(canvasSize: CGSize(width: 100, height: 100), fontScale: 0.02) == WatermarkLayout.minFontPixels, "Watermark font respects minimum pixel floor")
        check(WatermarkLayout.resolvedFontSize(canvasSize: CGSize(width: 20000, height: 20000), fontScale: 0.12) == WatermarkLayout.maxFontPixels, "Watermark font respects maximum pixel ceiling")
        // Tiling grid: 0-degree even spacing, half-step stagger, corner coverage, and maxCount cap
        let orthoTiles = WatermarkLayout.tileCenters(canvasSize: CGSize(width: 600, height: 400), unitSize: CGSize(width: 100, height: 40), angleDegrees: 0, spacingRatio: 1.0)
        let row0Xs = orthoTiles.filter { abs($0.y - 200) < 0.5 }.map(\.x).sorted()
        let row1Xs = orthoTiles.filter { abs($0.y - 280) < 0.5 }.map(\.x).sorted()
        let evenSpacingOK = row0Xs.count >= 2 && abs((row0Xs[1] - row0Xs[0]) - 200) < 0.5
        let staggerOK = !row0Xs.isEmpty && !row1Xs.isEmpty && row1Xs.contains { x1 in row0Xs.contains { abs((x1 - $0) - 100) < 0.5 } }
        check(evenSpacingOK && staggerOK, "Watermark tiling grid has even 0-deg spacing and half-step row stagger")
        let diagTiles = WatermarkLayout.tileCenters(canvasSize: CGSize(width: 800, height: 600), unitSize: CGSize(width: 120, height: 40), angleDegrees: -30, spacingRatio: 1.0)
        let coversTL = diagTiles.contains { $0.x < 160 && $0.y < 160 }
        let coversTR = diagTiles.contains { $0.x > 640 && $0.y < 160 }
        let coversBL = diagTiles.contains { $0.x < 160 && $0.y > 440 }
        let coversBR = diagTiles.contains { $0.x > 640 && $0.y > 440 }
        check(coversTL && coversTR && coversBL && coversBR, "Watermark diagonal tiling covers all four corners of canvas")
        let cappedTiles = WatermarkLayout.tileCenters(canvasSize: CGSize(width: 2000, height: 20000), unitSize: CGSize(width: 40, height: 20), angleDegrees: -30, spacingRatio: 0.3, maxCount: 2000)
        check(cappedTiles.count <= 2000 && cappedTiles.count > 100, "Watermark tiling enforces maxCount cap on huge images")
        // Rendering pixel smoke tests
        let solidCanvas = Renderer.bitmap(size: CGSize(width: 400, height: 300)) {
            NSColor(hex: 0x1E2228).setFill()
            NSBezierPath(rect: CGRect(x: 0, y: 0, width: 400, height: 300)).fill()
        }
        let plainRender = Renderer.render(solidCanvas, marks: [])
        let emptyWMRender = Renderer.render(solidCanvas, marks: [], watermark: WatermarkSettings(text: "   "))
        check(plainRender.png == emptyWMRender.png, "Empty/whitespace watermark produces pixel-identical output")
        func regionHasDiff(_ base: NSImage, _ target: NSImage, rect: CGRect) -> Double {
            guard let repA = NSBitmapImageRep(data: base.png!), let repB = NSBitmapImageRep(data: target.png!) else { return 0 }
            var totalDiff = 0.0
            for y in Int(rect.minY)..<Int(rect.maxY) {
                for x in Int(rect.minX)..<Int(rect.maxX) {
                    guard let ca = repA.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                          let cb = repB.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    totalDiff += abs(ca.redComponent - cb.redComponent) + abs(ca.greenComponent - cb.greenComponent) + abs(ca.blueComponent - cb.blueComponent)
                }
            }
            return totalDiff
        }
        let brWM = WatermarkSettings(text: "CONFIDENTIAL", mode: .single, position: .bottomRight, margin: 0.03, opacity: 0.8, fontScale: 0.08, colorMode: .manual, colorHex: 0xFFFFFF, shadow: true)
        let brRendered = Renderer.render(solidCanvas, marks: [], watermark: brWM)
        let brDiff = regionHasDiff(plainRender, brRendered, rect: CGRect(x: 160, y: 220, width: 230, height: 75))
        let tlDiff = regionHasDiff(plainRender, brRendered, rect: CGRect(x: 5, y: 5, width: 100, height: 60))
        check(brDiff > 10 && tlDiff < 0.01, "Single bottom-right text watermark draws only in bottom-right region")
        let lowOpWM = WatermarkSettings(text: "CONFIDENTIAL", mode: .single, position: .bottomRight, margin: 0.03, opacity: 0.2, fontScale: 0.08, colorMode: .manual, colorHex: 0xFFFFFF, shadow: false)
        let highOpWM = WatermarkSettings(text: "CONFIDENTIAL", mode: .single, position: .bottomRight, margin: 0.03, opacity: 0.9, fontScale: 0.08, colorMode: .manual, colorHex: 0xFFFFFF, shadow: false)
        let lowDiff = regionHasDiff(plainRender, Renderer.render(solidCanvas, marks: [], watermark: lowOpWM), rect: CGRect(x: 160, y: 220, width: 230, height: 75))
        let highDiff = regionHasDiff(plainRender, Renderer.render(solidCanvas, marks: [], watermark: highOpWM), rect: CGRect(x: 160, y: 220, width: 230, height: 75))
        check(highDiff > lowDiff * 2.0, "Watermark opacity controls rendered pixel intensity")
        let sampleLogo = Renderer.bitmap(size: CGSize(width: 64, height: 64)) {
            NSColor(hex: 0x34D1B2).setFill()
            NSBezierPath(ovalIn: CGRect(x: 4, y: 4, width: 56, height: 56)).fill()
        }
        let logoWM = WatermarkSettings(text: "", logoFileName: "logo.png", logoScale: 0.2, mode: .single, position: .topLeft, margin: 0.04, opacity: 0.85)
        let logoRendered = Renderer.render(solidCanvas, marks: [], watermark: logoWM, watermarkLogo: sampleLogo)
        check(regionHasDiff(plainRender, logoRendered, rect: CGRect(x: 5, y: 5, width: 90, height: 90)) > 10, "Single Logo watermark renders at top-left")
        let tiledWM = WatermarkSettings(text: "INTERNAL", mode: .tiled, opacity: 0.6, fontScale: 0.07, colorMode: .manual, colorHex: 0xFFFFFF, tileAngle: -30, tileSpacing: 0.8)
        let tiledRendered = Renderer.render(solidCanvas, marks: [], watermark: tiledWM)
        check(regionHasDiff(plainRender, tiledRendered, rect: CGRect(x: 0, y: 0, width: 200, height: 150)) > 5
            && regionHasDiff(plainRender, tiledRendered, rect: CGRect(x: 200, y: 150, width: 200, height: 150)) > 5, "Tiled watermark draws across multiple canvas quadrants")
        // Backdrop + padding: watermark can land inside the padding area of the full canvas
        let paddedBase = Renderer.render(solidCanvas, marks: [], backdrop: .ink, padding: 80)
        let paddedWM = WatermarkSettings(text: "SIGN", mode: .single, position: .bottomRight, margin: 0.02, opacity: 0.9, fontScale: 0.06, colorMode: .manual, colorHex: 0xFFFFFF)
        let paddedWithWM = Renderer.render(solidCanvas, marks: [], backdrop: .ink, padding: 80, watermark: paddedWM)
        let padBottomBand = CGRect(x: 380, y: paddedBase.pixelSize.height - 75, width: 175, height: 70)
        check(regionHasDiff(paddedBase, paddedWithWM, rect: padBottomBand) > 5, "Watermark renders over full canvas including backdrop padding")
        // Watermark Auto Color-by-Luminance self-tests
        func regionSignedLumaDelta(_ base: NSImage, _ target: NSImage, rect: CGRect) -> Double {
            guard let repA = NSBitmapImageRep(data: base.png!), let repB = NSBitmapImageRep(data: target.png!) else { return 0 }
            var delta = 0.0
            for y in Int(rect.minY)..<Int(rect.maxY) {
                for x in Int(rect.minX)..<Int(rect.maxX) {
                    guard let ca = repA.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          let cb = repB.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    let la = WatermarkAutoColor.relativeLuminance(r: Double(ca.redComponent), g: Double(ca.greenComponent), b: Double(ca.blueComponent))
                    let lb = WatermarkAutoColor.relativeLuminance(r: Double(cb.redComponent), g: Double(cb.greenComponent), b: Double(cb.blueComponent))
                    delta += (lb - la)
                }
            }
            return delta
        }
        check(WatermarkAutoColor.style(forLuminance: 0.95) == WatermarkAutoColor.darkTextStyle && WatermarkAutoColor.style(forLuminance: 0.10) == WatermarkAutoColor.lightTextStyle, "WatermarkAutoColor picks dark text on bright luminance and light text on dark luminance")
        let whiteCanvas = Renderer.bitmap(size: CGSize(width: 400, height: 300)) {
            NSColor.white.setFill()
            NSBezierPath(rect: CGRect(x: 0, y: 0, width: 400, height: 300)).fill()
        }
        let whitePlain = Renderer.render(whiteCanvas, marks: [])
        let autoSingleWM = WatermarkSettings(text: "CONFIDENTIAL", mode: .single, position: .bottomRight, margin: 0.03, opacity: 0.85, fontScale: 0.08, colorMode: .auto, shadow: true)
        let whiteAutoRendered = Renderer.render(whiteCanvas, marks: [], watermark: autoSingleWM)
        let brRegion = CGRect(x: 140, y: 210, width: 255, height: 85)
        check(regionSignedLumaDelta(whitePlain, whiteAutoRendered, rect: brRegion) < -5.0, "Auto color on pure white canvas darkens watermark region (dark text)")
        let darkAutoRendered = Renderer.render(solidCanvas, marks: [], watermark: autoSingleWM)
        check(regionSignedLumaDelta(plainRender, darkAutoRendered, rect: brRegion) > 5.0, "Auto color on dark canvas lightens watermark region (light text)")
        // Split canvas: top half black, bottom half white
        let splitCanvas = Renderer.bitmap(size: CGSize(width: 400, height: 300)) {
            NSColor.black.setFill()
            NSBezierPath(rect: CGRect(x: 0, y: 0, width: 400, height: 150)).fill()
            NSColor.white.setFill()
            NSBezierPath(rect: CGRect(x: 0, y: 150, width: 400, height: 150)).fill()
        }
        let splitPlain = Renderer.render(splitCanvas, marks: [])
        let splitAutoBR = Renderer.render(splitCanvas, marks: [], watermark: autoSingleWM)
        check(regionSignedLumaDelta(splitPlain, splitAutoBR, rect: brRegion) < -5.0, "Auto color single bottom-right on top-black/bottom-white split canvas picks dark text from bottom-white region")
        let autoTopLeftWM = WatermarkSettings(text: "CONFIDENTIAL", mode: .single, position: .topLeft, margin: 0.03, opacity: 0.85, fontScale: 0.08, colorMode: .auto, shadow: true)
        let splitAutoTL = Renderer.render(splitCanvas, marks: [], watermark: autoTopLeftWM)
        check(regionSignedLumaDelta(splitPlain, splitAutoTL, rect: CGRect(x: 5, y: 5, width: 255, height: 85)) > 5.0, "Auto color single top-left on top-black/bottom-white split canvas picks light text from top-black region")
        // Tiled on split canvas draws across all 4 quadrants using whole-canvas average (with default shadow visible on both halves)
        let autoTiledShadowWM = WatermarkSettings(text: "INTERNAL", mode: .tiled, opacity: 0.7, fontScale: 0.07, colorMode: .auto, shadow: true, tileAngle: -30, tileSpacing: 0.8)
        let splitTiled = Renderer.render(splitCanvas, marks: [], watermark: autoTiledShadowWM)
        check(regionHasDiff(splitPlain, splitTiled, rect: CGRect(x: 0, y: 0, width: 200, height: 150)) > 2
            && regionHasDiff(splitPlain, splitTiled, rect: CGRect(x: 200, y: 0, width: 200, height: 150)) > 2
            && regionHasDiff(splitPlain, splitTiled, rect: CGRect(x: 0, y: 150, width: 200, height: 150)) > 2
            && regionHasDiff(splitPlain, splitTiled, rect: CGRect(x: 200, y: 150, width: 200, height: 150)) > 2, "Auto color tiled watermark on split canvas draws across all four quadrants")
        // Clearly bright canvas (75% white, 25% mid-gray) tiled uses dark text consistently across both regions
        let autoTiledWM = WatermarkSettings(text: "INTERNAL", mode: .tiled, opacity: 0.7, fontScale: 0.07, colorMode: .auto, shadow: false, tileAngle: -30, tileSpacing: 0.8)
        let mostlyLightCanvas = Renderer.bitmap(size: CGSize(width: 400, height: 300)) {
            NSColor(hex: 0x787878).setFill()
            NSBezierPath(rect: CGRect(x: 0, y: 0, width: 400, height: 75)).fill()
            NSColor.white.setFill()
            NSBezierPath(rect: CGRect(x: 0, y: 75, width: 400, height: 225)).fill()
        }
        let mostlyLightPlain = Renderer.render(mostlyLightCanvas, marks: [])
        let mostlyLightTiled = Renderer.render(mostlyLightCanvas, marks: [], watermark: autoTiledWM)
        check(regionSignedLumaDelta(mostlyLightPlain, mostlyLightTiled, rect: CGRect(x: 0, y: 0, width: 400, height: 75)) < -1.0
            && regionSignedLumaDelta(mostlyLightPlain, mostlyLightTiled, rect: CGRect(x: 0, y: 150, width: 400, height: 150)) < -3.0, "Auto color tiled watermark on bright canvas uses one shared dark text color across all tiles")
        // Manual white on pure white canvas stays white (not overridden by auto)
        let manualWhiteWM = WatermarkSettings(text: "CONFIDENTIAL", mode: .single, position: .bottomRight, margin: 0.03, opacity: 0.85, fontScale: 0.08, colorMode: .manual, colorHex: 0xFFFFFF, shadow: false)
        let whiteManualRendered = Renderer.render(whiteCanvas, marks: [], watermark: manualWhiteWM)
        check(regionHasDiff(whitePlain, whiteManualRendered, rect: brRegion) < 0.01, "Manual white text on white canvas is not overridden by auto color")
        // Solid-color Logo + auto (no text) preserves original hue (never recolored to gray/black/white)
        let redLogo = Renderer.bitmap(size: CGSize(width: 64, height: 64)) {
            NSColor(hex: 0xE53935).setFill()
            NSBezierPath(ovalIn: CGRect(x: 4, y: 4, width: 56, height: 56)).fill()
        }
        let autoLogoOnlyWM = WatermarkSettings(text: "", logoFileName: "logo.png", logoScale: 0.25, mode: .single, position: .topLeft, margin: 0.04, opacity: 0.9, colorMode: .auto, shadow: false)
        let whiteAutoLogo = Renderer.render(whiteCanvas, marks: [], watermark: autoLogoOnlyWM, watermarkLogo: redLogo)
        let logoRep = NSBitmapImageRep(data: whiteAutoLogo.png!)!
        var foundRedLogoPixel = false
        for y in 15..<85 {
            for x in 15..<85 {
                if let c = logoRep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                   c.redComponent > 0.75 && (c.redComponent - c.greenComponent) > 0.45 && (c.redComponent - c.blueComponent) > 0.45 {
                    foundRedLogoPixel = true
                    break
                }
            }
            if foundRedLogoPixel { break }
        }
        check(foundRedLogoPixel, "Auto color does not recolor Logo image (original red hue preserved on white canvas)")
        // Watermark Stage 2: WatermarkStore persistence, Logo copy & source-delete resilience, and resetStoredPreferences
        let wmSuite = "qingshot.watermark-store.self-test"
        let wmDefaults = UserDefaults(suiteName: wmSuite)!
        wmDefaults.removePersistentDomain(forName: wmSuite)
        let wmTempRoot = FileManager.default.temporaryDirectory.appendingPathComponent("qingshot-wm-test-\(UUID().uuidString)", isDirectory: true)
        let wmBaseDir = wmTempRoot.appendingPathComponent("Watermark", isDirectory: true)
        let wmSourceLogo = wmTempRoot.appendingPathComponent("source-logo.png")
        defer {
            try? FileManager.default.removeItem(at: wmTempRoot)
            wmDefaults.removePersistentDomain(forName: wmSuite)
        }
        try? FileManager.default.createDirectory(at: wmTempRoot, withIntermediateDirectories: true)
        try? sampleLogo.png?.write(to: wmSourceLogo, options: .atomic)
        let wmStore = WatermarkStore(defaults: wmDefaults, baseDirectory: wmBaseDir)
        wmStore.settings.text = "Team Internal"
        wmStore.settings.mode = .tiled
        try? wmStore.importLogo(from: wmSourceLogo)
        check(wmStore.cachedLogo != nil && !wmStore.logoMissing && wmStore.settings.logoFileName == "logo.png" && wmStore.hintSeen == true, "WatermarkStore imports logo copy and marks hintSeen")
        try? FileManager.default.removeItem(at: wmSourceLogo)
        let reloadedWMStore = WatermarkStore(defaults: wmDefaults, baseDirectory: wmBaseDir)
        check(reloadedWMStore.settings.text == "Team Internal" && reloadedWMStore.settings.mode == .tiled && reloadedWMStore.cachedLogo != nil && !reloadedWMStore.logoMissing, "WatermarkStore keeps logo readable after original source file is deleted")
        // Simulate missing/corrupt stored logo copy
        if let name = reloadedWMStore.settings.logoFileName {
            try? FileManager.default.removeItem(at: wmBaseDir.appendingPathComponent(name))
        }
        reloadedWMStore.reloadLogo()
        check(reloadedWMStore.logoMissing == true && reloadedWMStore.cachedLogo == nil, "WatermarkStore flags missing logo file gracefully")
        reloadedWMStore.settings.text = ""
        check(reloadedWMStore.isEffectivelyEmpty == true, "WatermarkStore with missing logo and empty text is effectively empty")
        // Reset stored preferences clears watermark keys
        reloadedWMStore.settings.text = "Keep Me"
        reloadedWMStore.hintSeen = true
        PreferencesStore.resetStoredPreferences(in: wmDefaults)
        let afterResetWM = WatermarkStore(defaults: wmDefaults, baseDirectory: wmBaseDir)
        check(afterResetWM.settings == .defaultValue && afterResetWM.hintSeen == false, "PreferencesStore.resetStoredPreferences clears watermark settings and hint flag")
        // Screen Recording v1: Geometry, Naming, State Machine, Stopwatch, Preferences, and Segment Merge
        let nativeRetina = RecordingGeometry.pixelDimensions(pointSize: CGSize(width: 1512, height: 982), scale: 2, resolution: .native)
        check(nativeRetina.width == 3024 && nativeRetina.height == 1964, "RecordingGeometry computes native 2x Retina pixel dimensions")
        let std1x = RecordingGeometry.pixelDimensions(pointSize: CGSize(width: 1512, height: 982), scale: 2, resolution: .standard1x)
        check(std1x.width == 1512 && std1x.height == 982, "RecordingGeometry computes 1x standard pixel dimensions")
        let oddDims = RecordingGeometry.pixelDimensions(pointSize: CGSize(width: 333.4, height: 101.2), scale: 1, resolution: .native)
        check(oddDims.width == 332 && oddDims.height == 100 && oddDims.width % 2 == 0 && oddDims.height % 2 == 0, "RecordingGeometry rounds odd sizes down to even pixel dimensions")
        let minDims = RecordingGeometry.pixelDimensions(pointSize: CGSize(width: 0.4, height: 1.0), scale: 1, resolution: .native)
        check(minDims.width == 2 && minDims.height == 2, "RecordingGeometry enforces minimum 2x2 pixel dimensions")
        // sourceRect multi-display + Y-flip conversion
        let mainDisplay = NSRect(x: 0, y: 0, width: 1512, height: 982)
        let mainSel = NSRect(x: 100, y: 200, width: 800, height: 500) // AppKit global: top at y=700, so CG top = 982 - 700 = 282
        let mainSource = RecordingGeometry.sourceRectInDisplay(globalSelection: mainSel, displayFrame: mainDisplay)
        check(mainSource == CGRect(x: 100, y: 282, width: 800, height: 500), "RecordingGeometry converts main display selection with Y-flip")
        let extDisplay = NSRect(x: -1920, y: -1080, width: 1920, height: 1080)
        let extSel = NSRect(x: -1720, y: -680, width: 600, height: 400) // maxY = -280, localY = 0 - (-280) = 280, localX = 200
        let extSource = RecordingGeometry.sourceRectInDisplay(globalSelection: extSel, displayFrame: extDisplay)
        check(extSource == CGRect(x: 200, y: 280, width: 600, height: 400), "RecordingGeometry converts negative-offset external display selection")
        let exteriorBorder = RecordingGeometry.exteriorBorderFrame(for: mainSel, borderWidth: 2, gap: 1)
        check(exteriorBorder.minX == 97 && exteriorBorder.minY == 197 && exteriorBorder.width == 806 && exteriorBorder.height == 506, "RecordingGeometry places border frame strictly outside capture rect")
        // Filename collision suffix
        let fakeDir = URL(fileURLWithPath: "/tmp/qingshot-naming-test", isDirectory: true)
        var existingNames: Set<String> = []
        let firstRecURL = RecordingFileNaming.uniqueURL(in: fakeDir, date: fixedDate, timeZone: fixedTZ, fileExtension: "mp4", fileExists: { existingNames.contains($0.lastPathComponent) })
        check(firstRecURL.lastPathComponent == "QingShot-20261207-090500.mp4", "RecordingFileNaming formats timestamped base filename")
        existingNames.insert(firstRecURL.lastPathComponent)
        let secondRecURL = RecordingFileNaming.uniqueURL(in: fakeDir, date: fixedDate, timeZone: fixedTZ, fileExtension: "mp4", fileExists: { existingNames.contains($0.lastPathComponent) })
        check(secondRecURL.lastPathComponent == "QingShot-20261207-090500-2.mp4", "RecordingFileNaming appends -2 on collision")
        existingNames.insert(secondRecURL.lastPathComponent)
        let thirdRecURL = RecordingFileNaming.uniqueURL(in: fakeDir, date: fixedDate, timeZone: fixedTZ, fileExtension: "mp4", fileExists: { existingNames.contains($0.lastPathComponent) })
        check(thirdRecURL.lastPathComponent == "QingShot-20261207-090500-3.mp4", "RecordingFileNaming increments collision suffix to -3")
        // State machine transitions
        check(
            RecordingState.idle.canTransition(to: .selecting)
            && RecordingState.selecting.canTransition(to: .setup)
            && RecordingState.setup.canTransition(to: .countdown(3))
            && RecordingState.countdown(1).canTransition(to: .recording)
            && RecordingState.recording.canTransition(to: .paused)
            && RecordingState.paused.canTransition(to: .recording)
            && RecordingState.paused.canTransition(to: .finishing)
            && RecordingState.finishing.canTransition(to: .idle)
            && !RecordingState.idle.canTransition(to: .paused)
            && !RecordingState.selecting.canTransition(to: .finishing),
            "RecordingState validates legal and illegal state transitions"
        )
        // Stopwatch with injected fake clock: record 3s -> pause 2s -> resume 1s -> 4s
        var fakeTime: TimeInterval = 100.0
        var stopwatch = RecordingStopwatch(clock: { fakeTime })
        stopwatch.start()
        fakeTime += 3.0
        stopwatch.pause()
        fakeTime += 2.0
        check(abs(stopwatch.elapsed() - 3.0) < 0.001, "RecordingStopwatch excludes paused interval")
        stopwatch.resume()
        fakeTime += 1.0
        let finalElapsed = stopwatch.stop()
        check(abs(finalElapsed - 4.0) < 0.001 && RecordingStopwatch.format(finalElapsed) == "00:04" && RecordingStopwatch.format(3665) == "1:01:05", "RecordingStopwatch accumulates active duration accurately and formats time")
        // RecordingPreferencesStore defaults, persistence, and reset
        let recPrefSuite = "qingshot.rec-prefs.self-test"
        let recPrefDefaults = UserDefaults(suiteName: recPrefSuite)!
        recPrefDefaults.removePersistentDomain(forName: recPrefSuite)
        defer { recPrefDefaults.removePersistentDomain(forName: recPrefSuite) }
        let recPrefStore = RecordingPreferencesStore(defaults: recPrefDefaults)
        check(
            recPrefStore.settings.capturesSystemAudio == false
            && recPrefStore.settings.capturesMicrophone == false
            && recPrefStore.settings.showsCursor == true
            && recPrefStore.settings.showMouseClicks == false
            && recPrefStore.settings.frameRate == .fps30
            && recPrefStore.settings.resolution == .native
            && recPrefStore.settings.format == .mp4H264
            && recPrefStore.settings.countdown == .three
            && recPrefStore.settings.showResultPanel == true
            && recPrefStore.settings.revealInFinderAfterSave == false,
            "RecordingPreferencesStore has expected v1 defaults"
        )
        recPrefStore.settings.capturesSystemAudio = true
        recPrefStore.settings.frameRate = .fps60
        recPrefStore.settings.format = .movHEVC
        recPrefStore.settings.countdown = .five
        let reloadedRecPrefs = RecordingPreferencesStore(defaults: recPrefDefaults)
        check(
            reloadedRecPrefs.settings.capturesSystemAudio == true
            && reloadedRecPrefs.settings.frameRate == .fps60
            && reloadedRecPrefs.settings.format == .movHEVC
            && reloadedRecPrefs.settings.countdown == .five,
            "RecordingPreferencesStore persists custom recording settings"
        )
        PreferencesStore.resetStoredPreferences(in: recPrefDefaults)
        check(RecordingPreferencesStore(defaults: recPrefDefaults).settings == .defaultValue, "PreferencesStore.resetStoredPreferences restores RecordingPreferencesStore defaults")
        // Two-segment merge test using AVAssetWriter + RecordingExporter.mergeSegments
        let segTestDir = FileManager.default.temporaryDirectory.appendingPathComponent("qingshot-segmerge-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: segTestDir) }
        try? FileManager.default.createDirectory(at: segTestDir, withIntermediateDirectories: true)
        let seg1URL = segTestDir.appendingPathComponent("seg-1.mp4")
        let seg2URL = segTestDir.appendingPathComponent("seg-2.mp4")
        let mergedURL = segTestDir.appendingPathComponent("merged.mp4")
        var mergeTestOK = false
        var mergeDone = false
        Task { @MainActor in
            defer { mergeDone = true }
            do {
                try await SelfTest.writeSyntheticMP4(to: seg1URL, width: 160, height: 120, frames: 15, fps: 30, fillRGB: (40, 180, 150))
                try await SelfTest.writeSyntheticMP4(to: seg2URL, width: 160, height: 120, frames: 15, fps: 30, fillRGB: (220, 90, 90))
                try await RecordingExporter.mergeSegments([seg1URL, seg2URL], to: mergedURL, fileType: .mp4)
                let artifact = await RecordingExporter.inspectArtifact(at: mergedURL)
                mergeTestOK = (artifact.pixelWidth == 160 && artifact.pixelHeight == 120 && artifact.duration >= 0.8 && artifact.duration <= 1.3 && artifact.fileSizeBytes > 0 && artifact.thumbnail != nil)
            } catch {
                fputs("Segment merge test error: \(error)\n", stderr)
                mergeTestOK = false
            }
        }
        let mergeDeadline = Date(timeIntervalSinceNow: 15)
        while !mergeDone && Date() < mergeDeadline {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.02))
        }
        check(mergeDone && mergeTestOK, "RecordingExporter merges two video segments preserving dimensions and summed duration")
        // Recording UX: non-silent start policy & overlay banner rules
        check(
            RecordingStartPolicy.evaluate(state: .idle, modelBusy: false, hasScreenPermission: true) == .proceed
            && RecordingStartPolicy.evaluate(state: .recording, modelBusy: false, hasScreenPermission: true) == .stopActiveRecording
            && RecordingStartPolicy.evaluate(state: .paused, modelBusy: false, hasScreenPermission: true) == .stopActiveRecording
            && RecordingStartPolicy.evaluate(state: .selecting, modelBusy: false, hasScreenPermission: true) == .cancelPreparing
            && RecordingStartPolicy.evaluate(state: .setup, modelBusy: false, hasScreenPermission: true) == .cancelPreparing
            && RecordingStartPolicy.evaluate(state: .countdown(2), modelBusy: false, hasScreenPermission: true) == .cancelPreparing
            && RecordingStartPolicy.evaluate(state: .finishing, modelBusy: false, hasScreenPermission: true) == .blockedSaving
            && RecordingStartPolicy.evaluate(state: .idle, modelBusy: true, hasScreenPermission: true) == .blockedModelBusy
            && RecordingStartPolicy.evaluate(state: .idle, modelBusy: false, hasScreenPermission: false) == .blockedNoPermission
            && RecordingStartPolicy.evaluate(state: .failed("err"), modelBusy: false, hasScreenPermission: true) == .recoverFromFailed,
            "RecordingStartPolicy routes every guard branch to explicit observable feedback"
        )
        check(
            RecordingOverlayBannerStyle.shouldShowTopBanner(purpose: .recording)
            && !RecordingOverlayBannerStyle.shouldShowTopBanner(purpose: .screenshot)
            && RecordingOverlayBannerStyle.shouldAlwaysShowBottomHint(purpose: .recording)
            && !RecordingOverlayBannerStyle.shouldAlwaysShowBottomHint(purpose: .screenshot)
            && RecordingOverlayBannerStyle.shouldDrawRecordingBorder(purpose: .recording)
            && !RecordingOverlayBannerStyle.shouldDrawRecordingBorder(purpose: .screenshot)
            && !RecordingOverlayBannerStyle.topBannerText(mode: "area").isEmpty
            && !RecordingOverlayBannerStyle.topBannerText(mode: "window").isEmpty,
            "RecordingOverlayBannerStyle enables top banner, red border, and always-on hints only for recording mode"
        )
        // Compression / ImageExporter self-tests
        let noisyGradient = Renderer.bitmap(size: CGSize(width: 600, height: 400)) {
            NSGradient(colors: [NSColor(hex: 0x0D8A72), NSColor(hex: 0x2F80ED), NSColor(hex: 0xF5A623)])!
                .draw(in: NSRect(x: 0, y: 0, width: 600, height: 400), angle: 32)
            var seed: UInt64 = 0x123456789ABCDEF
            for y in stride(from: 0, to: 400, by: 2) {
                for x in stride(from: 0, to: 600, by: 2) {
                    seed = seed &* 6364136223846793005 &+ 1442695040888963407
                    let v = CGFloat((seed >> 33) & 0xFF) / 255.0
                    NSColor(calibratedWhite: v, alpha: 0.24).setFill()
                    NSBezierPath(rect: NSRect(x: x, y: y, width: 2, height: 2)).fill()
                }
            }
        }
        let legacyPNGData = noisyGradient.png!
        let defaultExportSettings = ExportSettings()
        let encodedJPEG = ImageExporter.encode(noisyGradient, settings: defaultExportSettings, purpose: .file)
        let jpegBytes = encodedJPEG.map { Array($0.data.prefix(2)) } ?? []
        check(
            encodedJPEG != nil
            && encodedJPEG!.format == .jpeg
            && jpegBytes == [0xFF, 0xD8]
            && encodedJPEG!.pixelSize == CGSize(width: 600, height: 400)
            && encodedJPEG!.data.count < legacyPNGData.count / 2,
            "ImageExporter encodes opaque image as JPEG (FF D8), preserving size and reducing bytes vs legacy PNG"
        )
        // Transparent rounded-corner image falls back to PNG under JPEG setting and preserves corner alpha
        let transparentCard = Renderer.bitmap(size: CGSize(width: 240, height: 180)) {
            NSColor.clear.setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: 240, height: 180)).fill()
            NSColor(hex: 0x0D8A72).setFill()
            NSBezierPath(roundedRect: NSRect(x: 10, y: 10, width: 220, height: 160), xRadius: 28, yRadius: 28).fill()
        }
        let encodedAlphaFallback = ImageExporter.encode(transparentCard, settings: defaultExportSettings, purpose: .file)
        let pngMagic = encodedAlphaFallback.map { Array($0.data.prefix(4)) } ?? []
        let decodedAlphaCorner: CGFloat = {
            guard let data = encodedAlphaFallback?.data,
                  let rep = NSBitmapImageRep(data: data),
                  let c = rep.colorAt(x: 2, y: 2)?.usingColorSpace(.sRGB) else { return 1.0 }
            return c.alphaComponent
        }()
        check(
            encodedAlphaFallback != nil
            && encodedAlphaFallback!.format == .png
            && !encodedAlphaFallback!.isOpaque
            && pngMagic == [0x89, 0x50, 0x4E, 0x47]
            && decodedAlphaCorner < 0.05,
            "ImageExporter falls back to PNG for transparent image under JPEG setting and preserves corner alpha"
        )
        // Opaque PNG strips alpha channel (decoded CGImage alphaInfo is none/noneSkip*)
        let pngSettings = ExportSettings(compressionEnabled: true, format: .png)
        let encodedOpaquePNG = ImageExporter.encode(noisyGradient, settings: pngSettings, purpose: .file)
        let opaquePNGAlphaInfo: CGImageAlphaInfo? = {
            guard let data = encodedOpaquePNG?.data,
                  let src = CGImageSourceCreateWithData(data as CFData, nil),
                  let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
            return cg.alphaInfo
        }()
        let alphaStripped = opaquePNGAlphaInfo == CGImageAlphaInfo.none || opaquePNGAlphaInfo == .noneSkipFirst || opaquePNGAlphaInfo == .noneSkipLast
        check(
            encodedOpaquePNG != nil && encodedOpaquePNG!.format == .png && encodedOpaquePNG!.isOpaque && alphaStripped,
            "ImageExporter strips alpha channel from fully opaque PNG output"
        )
        // Percentage quality tests: 10% < 90% < 100% (PNG), 100% outputs PNG magic, clamp 10...100, legacy string migration
        let encoded100 = ImageExporter.encode(noisyGradient, settings: ExportSettings(format: .jpeg, quality: 100), purpose: .file)
        let encoded10 = ImageExporter.encode(noisyGradient, settings: ExportSettings(format: .jpeg, quality: 10), purpose: .file)
        let encoded100Magic = encoded100.map { Array($0.data.prefix(4)) } ?? []
        check(
            encoded100 != nil && encoded10 != nil && encodedJPEG != nil
            && encoded100!.format == .png && encoded100Magic == [0x89, 0x50, 0x4E, 0x47]
            && encodedJPEG!.data.count < encoded100!.data.count
            && encoded10!.data.count < encodedJPEG!.data.count
            && ExportSettings.clampQuality(2) == 10 && ExportSettings.clampQuality(150) == 100,
            "ImageExporter supports 10-100% quality scale (10% < 90% < 100% PNG, 100% outputs PNG magic, clamps 10...100)"
        )
        let legacyHighJSON = #"{"compressionEnabled":true,"format":"jpeg","quality":"high","downscaleTo1x":false,"clipboardKeepsPNG":false}"#.data(using: .utf8)!
        let legacyStdJSON = #"{"compressionEnabled":true,"format":"jpeg","quality":"standard"}"#.data(using: .utf8)!
        let legacySmallJSON = #"{"compressionEnabled":true,"format":"jpeg","quality":"small"}"#.data(using: .utf8)!
        check(
            (try? JSONDecoder().decode(ExportSettings.self, from: legacyHighJSON))?.quality == 90
            && (try? JSONDecoder().decode(ExportSettings.self, from: legacyStdJSON))?.quality == 80
            && (try? JSONDecoder().decode(ExportSettings.self, from: legacySmallJSON))?.quality == 70,
            "ExportSettings migrates legacy string quality tiers (high->90, standard->80, small->70)"
        )
        // Capsule presentation & version gate & exact size estimation parity
        let capLossy = ExportCapsulePresenter.evaluate(settings: ExportSettings(format: .jpeg, quality: 85), isOpaque: true)
        let cap100 = ExportCapsulePresenter.evaluate(settings: ExportSettings(format: .jpeg, quality: 100), isOpaque: true)
        let capOff = ExportCapsulePresenter.evaluate(settings: ExportSettings(compressionEnabled: false, format: .jpeg, quality: 85), isOpaque: true)
        let capAlpha = ExportCapsulePresenter.evaluate(settings: ExportSettings(format: .jpeg, quality: 85), isOpaque: false)
        check(
            capLossy.mode == .lossy(format: .jpeg, quality: 85) && !capLossy.isSliderDisabled
            && cap100.mode == .losslessPNG && !cap100.isSliderDisabled && cap100.badgeText == L("PNG（无损）")
            && capOff.mode == .losslessPNG && capOff.isSliderDisabled && capOff.badgeText == L("PNG（无损）")
            && capAlpha.mode == .transparentPNG && capAlpha.isSliderDisabled && capAlpha.badgeText == L("PNG（透明）"),
            "ExportCapsulePresenter resolves lossy, lossless 100%, compression-off, and transparent PNG states accurately"
        )
        var verGate = EstimationVersionGate()
        let v1 = verGate.nextVersion()
        let v2 = verGate.nextVersion()
        check(!verGate.shouldAccept(v1) && verGate.shouldAccept(v2), "EstimationVersionGate accepts only the latest queued estimation version")
        let estMetrics = ImageExporter.extractCGImage(from: noisyGradient).flatMap {
            ImageExporter.estimateEncodedMetrics(cgImage: $0, pointSize: noisyGradient.size, settings: defaultExportSettings, purpose: .file)
        }
        check(estMetrics?.bytes == encodedJPEG?.data.count && estMetrics?.isOpaque == true, "Export size estimation matches actual encoded byte count identically")
        // 1x downscale: explicit 2x NSImage (point size 400x250, pixels 800x500) -> 400x250
        let retina2xRep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 500, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        retina2xRep.size = NSSize(width: 400, height: 250)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: retina2xRep)
        NSColor(hex: 0x2F80ED).setFill()
        NSBezierPath(rect: NSRect(x: 0, y: 0, width: 400, height: 250)).fill()
        NSGraphicsContext.restoreGraphicsState()
        let retina2xImage = NSImage(size: NSSize(width: 400, height: 250))
        retina2xImage.addRepresentation(retina2xRep)
        let downscaleSettings = ExportSettings(compressionEnabled: true, format: .jpeg, quality: 90, downscaleTo1x: true)
        let encoded1x = ImageExporter.encode(retina2xImage, settings: downscaleSettings, purpose: .file)
        let pixelSized1x = ImageExporter.encode(noisyGradient, settings: ExportSettings(compressionEnabled: false, downscaleTo1x: true), purpose: .file)
        check(
            encoded1x?.pixelSize == CGSize(width: 400, height: 250)
            && pixelSized1x?.pixelSize == CGSize(width: 300, height: 200)
            && pixelSized1x?.format == .png,
            "ImageExporter downscales 2x images to 1x (both point-scaled and pixel-sized, independent of compression toggle)"
        )
        // Clipboard dual-write (JPEG + PNG on same item), clipboardKeepsPNG, and transparent PNG-only
        let pb = NSPasteboard(name: NSPasteboard.Name("qingshot.export.selftest.\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        let dualClip = ImageExporter.writeToPasteboard(image: noisyGradient, settings: ExportSettings(), pasteboard: pb)
        let dualItem = pb.pasteboardItems?.first
        let dualHasJPEG = (dualItem?.data(forType: NSPasteboard.PasteboardType(UTType.jpeg.identifier))?.prefix(2)).map(Array.init) == [0xFF, 0xD8]
        let dualHasPNG = (dualItem?.data(forType: .png)?.prefix(4)).map(Array.init) == [0x89, 0x50, 0x4E, 0x47]
        check(
            dualClip != nil && pb.pasteboardItems?.count == 1 && dualHasJPEG && dualHasPNG,
            "ImageExporter writes both public.jpeg and public.png on the same NSPasteboardItem by default"
        )
        let keepPNGSettings = ExportSettings(compressionEnabled: true, format: .jpeg, clipboardKeepsPNG: true)
        _ = ImageExporter.writeToPasteboard(image: noisyGradient, settings: keepPNGSettings, pasteboard: pb)
        let keepPNGItem = pb.pasteboardItems?.first
        check(
            pb.pasteboardItems?.count == 1
            && keepPNGItem?.data(forType: .png) != nil
            && keepPNGItem?.data(forType: NSPasteboard.PasteboardType(UTType.jpeg.identifier)) == nil,
            "ImageExporter writes PNG-only to pasteboard when clipboardKeepsPNG is enabled"
        )
        _ = ImageExporter.writeToPasteboard(image: transparentCard, settings: ExportSettings(), pasteboard: pb)
        let alphaClipItem = pb.pasteboardItems?.first
        check(
            pb.pasteboardItems?.count == 1
            && alphaClipItem?.data(forType: .png) != nil
            && alphaClipItem?.data(forType: NSPasteboard.PasteboardType(UTType.jpeg.identifier)) == nil,
            "ImageExporter writes PNG-only to pasteboard for transparent images"
        )
        // Save panel spec: opaque -> jpg, transparent -> png, 100% -> png
        let opaqueSaveSpec = ImageExporter.savePanelSpec(for: noisyGradient, settings: ExportSettings())
        let alphaSaveSpec = ImageExporter.savePanelSpec(for: transparentCard, settings: ExportSettings())
        let lossless100SaveSpec = ImageExporter.savePanelSpec(for: noisyGradient, settings: ExportSettings(format: .jpeg, quality: 100))
        check(
            opaqueSaveSpec.primaryFormat == .jpeg && opaqueSaveSpec.fileExtension == "jpg" && opaqueSaveSpec.allowedContentTypes.first == .jpeg
            && alphaSaveSpec.primaryFormat == .png && alphaSaveSpec.fileExtension == "png" && alphaSaveSpec.allowedContentTypes.first == .png
            && lossless100SaveSpec.primaryFormat == .png && lossless100SaveSpec.fileExtension == "png",
            "ImageExporter savePanelSpec selects jpg for opaque, png for transparent, and png for 100%"
        )
        // ExportPreferencesStore defaults, persistence, and resetStoredPreferences
        let expSuite = "qingshot.export-prefs.self-test"
        let expDefaults = UserDefaults(suiteName: expSuite)!
        expDefaults.removePersistentDomain(forName: expSuite)
        defer { expDefaults.removePersistentDomain(forName: expSuite) }
        let expStore = ExportPreferencesStore(defaults: expDefaults)
        check(
            expStore.settings.compressionEnabled == true
            && expStore.settings.format == .jpeg
            && expStore.settings.quality == 90
            && expStore.settings.downscaleTo1x == false
            && expStore.settings.clipboardKeepsPNG == false,
            "ExportPreferencesStore has expected defaults (JPEG 90%, compression on, 1x off, clipboard PNG off)"
        )
        expStore.settings.compressionEnabled = false
        expStore.settings.format = .heic
        expStore.settings.quality = 65
        expStore.settings.downscaleTo1x = true
        expStore.settings.clipboardKeepsPNG = true
        let reloadedExp = ExportPreferencesStore(defaults: expDefaults)
        check(
            reloadedExp.settings.compressionEnabled == false
            && reloadedExp.settings.format == .heic
            && reloadedExp.settings.quality == 65
            && reloadedExp.settings.downscaleTo1x == true
            && reloadedExp.settings.clipboardKeepsPNG == true,
            "ExportPreferencesStore persists custom export settings"
        )
        PreferencesStore.resetStoredPreferences(in: expDefaults)
        check(
            ExportPreferencesStore(defaults: expDefaults).settings == .defaultValue,
            "PreferencesStore.resetStoredPreferences restores ExportPreferencesStore defaults"
        )
        // Per-capture quality override: applies to copy/drag without mutating ExportPreferencesStore, resets on load()
        let perCapDir = FileManager.default.temporaryDirectory.appendingPathComponent("qingshot-percap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: perCapDir) }
        let perCapExpStore = ExportPreferencesStore(defaults: expDefaults)
        let perCapWMStore = WatermarkStore(defaults: expDefaults, baseDirectory: perCapDir.appendingPathComponent("WM", isDirectory: true))
        let perCapModel = ShotModel(recentStore: RecentCaptureStore(baseURL: perCapDir), watermarkStore: perCapWMStore, exportStore: perCapExpStore)
        perCapModel.load(noisyGradient, name: "Shot1", save: false)
        let defaultCopy = perCapModel.copy(pasteboard: pb)
        perCapModel.exportQualityOverride = 35
        let overrideCopy = perCapModel.copy(pasteboard: pb)
        let dragProvider = perCapModel.makeDragProvider()
        let dragHasJPEG = dragProvider.registeredTypeIdentifiers.contains(UTType.jpeg.identifier)
        check(
            defaultCopy != nil && overrideCopy != nil
            && overrideCopy!.data.count < defaultCopy!.data.count
            && perCapExpStore.settings.quality == 90
            && dragHasJPEG,
            "Per-capture exportQualityOverride affects copy/drag without mutating ExportPreferencesStore"
        )
        perCapModel.load(noisyGradient, name: "Shot2", save: false)
        check(perCapModel.exportQualityOverride == nil && perCapModel.effectiveExportSettings.quality == 90, "ShotModel.load resets per-capture exportQualityOverride to nil")
        runOverlayTextStabilitySelfTest(check: check)
        let request = VNRecognizeTextRequest();request.recognitionLevel = .accurate;request.recognitionLanguages = ["en-US","zh-Hans"]
        do {try VNImageRequestHandler(cgImage:demo.cgImage(forProposedRect:nil,context:nil,hints:nil)!,options:[:]).perform([request]);let text = (request.results ?? []).compactMap {$0.topCandidates(1).first?.string}.joined(separator:" ");check(text.contains("Capture") || text.contains("QING"),"Rendered image orientation and local OCR")} catch {check(false,"OCR: \(error)")}
        let dir = URL(fileURLWithPath:ProcessInfo.processInfo.environment["QINGSHOT_TEST_OUTPUT"] ?? NSTemporaryDirectory()).appendingPathComponent("qingshot-validation",isDirectory:true)
        try? FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        try? demo.png?.write(to:dir.appendingPathComponent("demo.png"));try? backdrop.png?.write(to:dir.appendingPathComponent("backdrop.png"));try? rendered.png?.write(to:dir.appendingPathComponent("redacted.png"))
        print("Artifacts: \(dir.path)");exit(failures == 0 ? 0 : 1)
    }

    private static func runOverlayTextStabilitySelfTest(check: (Bool, String) -> Void) {
        // 1. Validate cached font metrics and names
        let expectedFonts: [(NSFont, CGFloat)] = [
            (OverlayTextStyle.loupeCoordFont, 10),
            (OverlayTextStyle.loupeHexFont, 10),
            (OverlayTextStyle.hintKeyFont, 10.5),
            (OverlayTextStyle.hintLabelFont, 11),
            (OverlayTextStyle.badgeMonoFont, 11.5),
            (OverlayTextStyle.badgeTitleFont, 11.5),
            (OverlayTextStyle.badgeSubtitleFont, 11),
            (OverlayTextStyle.recordingBannerFont, 13),
            (OverlayTextStyle.statusBarTimerFont, 12)
        ]
        let allFontsValid = expectedFonts.allSatisfy { font, expectedSize in
            abs(font.pointSize - expectedSize) < 0.01 && !font.fontName.isEmpty
        }
        check(allFontsValid, "OverlayTextStyle cached fonts have expected pointSize and non-empty fontName")

        // 2. Validate all cached colors and attribute dictionaries use concrete sRGB NSColors
        let aquaAppearance = NSAppearance(named: .aqua)!
        let darkAppearance = NSAppearance(named: .darkAqua)!
        let allAttributeDicts: [[NSAttributedString.Key: Any]] = [
            OverlayTextStyle.loupeCoordAttributes,
            OverlayTextStyle.loupeHexAttributes,
            OverlayTextStyle.badgeLeadingPrimaryAttributes,
            OverlayTextStyle.badgeLeadingAccentAttributes,
            OverlayTextStyle.badgeTrailingAccentAttributes,
            OverlayTextStyle.badgeTrailingSecondaryAttributes,
            OverlayTextStyle.hintKeyAttributes,
            OverlayTextStyle.hintLabelAttributes,
            OverlayTextStyle.recordingBannerDarkAttributes,
            OverlayTextStyle.recordingBannerLightAttributes,
            OverlayTextStyle.recordingDimensionBadgeAttributes,
            OverlayTextStyle.statusBarTimerAttributes(isPaused: false, appearance: aquaAppearance),
            OverlayTextStyle.statusBarTimerAttributes(isPaused: true, appearance: darkAppearance),
            OverlayTextStyle.markNumberAttributes(size: 18),
            OverlayTextStyle.markTextAttributes(size: 20, color: .systemRed)
        ]
        let allColorsSRGB = allAttributeDicts.allSatisfy { attrs in
            guard let font = attrs[.font] as? NSFont,
                  font.pointSize > 0,
                  !font.fontName.isEmpty,
                  let color = attrs[.foregroundColor] as? NSColor else {
                return false
            }
            return color.type == .componentBased && color.colorSpace == .sRGB
        }
        check(allColorsSRGB, "OverlayTextStyle attribute dictionaries hold valid fonts and concrete sRGB colors")

        // 3. Validate static label cache hit and invalidation
        let beforeInv = OverlayTextStyle.measuredStaticLabel(style: .recordingBannerDark, text: RecordingOverlayBannerStyle.topBannerText(mode: "area"))
        OverlayTextStyle.invalidateDynamicCaches()
        let afterInv = OverlayTextStyle.measuredStaticLabel(style: .recordingBannerDark, text: RecordingOverlayBannerStyle.topBannerText(mode: "area"))
        check(beforeInv.size.width > 10 && abs(beforeInv.size.width - afterInv.size.width) < 0.5, "OverlayTextStyle static label cache rebuilds consistently after invalidation")

        // Helper: render into a fresh offscreen NSBitmapImageRep + NSGraphicsContext and verify non-transparent pixels
        func hasNonTransparentPixels(_ rep: NSBitmapImageRep) -> Bool {
            guard let data = rep.bitmapData else { return false }
            let w = rep.pixelsWide
            let h = rep.pixelsHigh
            let bpr = rep.bytesPerRow
            let spp = rep.samplesPerPixel
            for y in stride(from: 0, to: h, by: 2) {
                let row = data + y * bpr
                for x in stride(from: 0, to: w, by: 2) {
                    if row[x * spp + (spp - 1)] > 0 {
                        return true
                    }
                }
            }
            return false
        }

        func makeOffscreenRep(width: Int, height: Int) -> NSBitmapImageRep {
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )!
            rep.size = NSSize(width: width, height: height)
            return rep
        }

        func withFlippedOffscreenContext(rep: NSBitmapImageRep, appearance: NSAppearance, _ body: () -> Void) {
            NSGraphicsContext.saveGraphicsState()
            let baseCtx = NSGraphicsContext(bitmapImageRep: rep)!
            let cg = baseCtx.cgContext
            cg.translateBy(x: 0, y: CGFloat(rep.pixelsHigh))
            cg.scaleBy(x: 1, y: -1)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
            appearance.performAsCurrentDrawingAppearance {
                body()
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        // 4. Stress test >= 2000 draws per text category across aqua and darkAqua
        let iterationsPerAppearance = 1000 // 1000 aqua + 1000 darkAqua = 2000 total per category
        let appearances: [(NSAppearance, Bool)] = [(aquaAppearance, false), (darkAppearance, true)]
        var loupeNonEmpty = true
        var badgeNormalNonEmpty = true
        var badgeAccentNonEmpty = true
        var hintNonEmpty = true
        var bannerNonEmpty = true
        var recDimNonEmpty = true

        for (appearance, isDark) in appearances {
            // 4a. Loupe coord & hex text
            let loupeRep = makeOffscreenRep(width: 220, height: 64)
            withFlippedOffscreenContext(rep: loupeRep, appearance: appearance) {
                for i in 0..<iterationsPerAppearance {
                    let coord = "X:\(120 + (i % 500)) Y:\(240 + (i % 300))"
                    let hex = String(format: "#%02X%02X%02X", (i * 3) & 0xFF, (i * 7) & 0xFF, (i * 11) & 0xFF)
                    (coord as NSString).draw(at: NSPoint(x: 8, y: 6), withAttributes: OverlayTextStyle.loupeCoordAttributes)
                    (hex as NSString).draw(at: NSPoint(x: 8, y: 26), withAttributes: OverlayTextStyle.loupeHexAttributes)
                }
            }
            loupeNonEmpty = loupeNonEmpty && hasNonTransparentPixels(loupeRep)

            // 4b. Badge leading/trailing (accentLeading: false)
            let badgeNormalRep = makeOffscreenRep(width: 320, height: 48)
            withFlippedOffscreenContext(rep: badgeNormalRep, appearance: appearance) {
                let lAttrs = OverlayTextStyle.badgeLeadingAttributes(accentLeading: false)
                let tAttrs = OverlayTextStyle.badgeTrailingAttributes(accentLeading: false)
                for i in 0..<iterationsPerAppearance {
                    let leading = "Safari — Window \(i % 12)"
                    let trailing = "\(800 + (i % 200)) × \(600 + (i % 150)) px"
                    _ = (leading as NSString).size(withAttributes: lAttrs)
                    (leading as NSString).draw(at: NSPoint(x: 8, y: 10), withAttributes: lAttrs)
                    (trailing as NSString).draw(at: NSPoint(x: 160, y: 10), withAttributes: tAttrs)
                }
            }
            badgeNormalNonEmpty = badgeNormalNonEmpty && hasNonTransparentPixels(badgeNormalRep)

            // 4c. Badge leading/trailing (accentLeading: true)
            let badgeAccentRep = makeOffscreenRep(width: 320, height: 48)
            withFlippedOffscreenContext(rep: badgeAccentRep, appearance: appearance) {
                let lAttrs = OverlayTextStyle.badgeLeadingAttributes(accentLeading: true)
                let tAttrs = OverlayTextStyle.badgeTrailingAttributes(accentLeading: true)
                for i in 0..<iterationsPerAppearance {
                    let leading = "\(1024 + (i % 400)) × \(768 + (i % 200)) px"
                    let trailing = "2× Retina"
                    _ = (leading as NSString).size(withAttributes: lAttrs)
                    (leading as NSString).draw(at: NSPoint(x: 8, y: 10), withAttributes: lAttrs)
                    (trailing as NSString).draw(at: NSPoint(x: 180, y: 10), withAttributes: tAttrs)
                }
            }
            badgeAccentNonEmpty = badgeAccentNonEmpty && hasNonTransparentPixels(badgeAccentRep)

            // 4d. Bottom hint static cached labels
            let hintRep = makeOffscreenRep(width: 420, height: 48)
            withFlippedOffscreenContext(rep: hintRep, appearance: appearance) {
                let items = [
                    (L("拖动"), L("自由框选")),
                    ("C", L("复制色值")),
                    ("Esc", L("取消"))
                ]
                for i in 0..<iterationsPerAppearance {
                    let item = items[i % items.count]
                    let k = OverlayTextStyle.measuredStaticLabel(style: .hintKey, text: item.0)
                    let l = OverlayTextStyle.measuredStaticLabel(style: .hintLabel, text: item.1)
                    k.attributedString.draw(at: NSPoint(x: 10, y: 12))
                    l.attributedString.draw(at: NSPoint(x: 20 + k.size.width, y: 12))
                }
            }
            hintNonEmpty = hintNonEmpty && hasNonTransparentPixels(hintRep)

            // 4e. Recording top banner static cached label
            let bannerRep = makeOffscreenRep(width: 520, height: 56)
            withFlippedOffscreenContext(rep: bannerRep, appearance: appearance) {
                let bannerText = RecordingOverlayBannerStyle.topBannerText(mode: "area")
                let style: OverlayStaticLabelStyle = isDark ? .recordingBannerDark : .recordingBannerLight
                for _ in 0..<iterationsPerAppearance {
                    let label = OverlayTextStyle.measuredStaticLabel(style: style, text: bannerText)
                    label.attributedString.draw(in: NSRect(x: 12, y: 12, width: 496, height: label.size.height + 2))
                }
            }
            bannerNonEmpty = bannerNonEmpty && hasNonTransparentPixels(bannerRep)

            // 4f. RecordingBorderWindow dimension badge cached attributes
            let recDimRep = makeOffscreenRep(width: 280, height: 48)
            withFlippedOffscreenContext(rep: recDimRep, appearance: appearance) {
                let attrs = OverlayTextStyle.recordingDimensionBadgeAttributes
                for i in 0..<iterationsPerAppearance {
                    let text = "\(L("区域"))  ·  \(1280 + (i % 100)) × 720"
                    (text as NSString).draw(at: NSPoint(x: 10, y: 10), withAttributes: attrs)
                }
            }
            recDimNonEmpty = recDimNonEmpty && hasNonTransparentPixels(recDimRep)
        }

        check(loupeNonEmpty, "Overlay text stress test: >= 2000 loupe coord/hex draws across aqua & darkAqua")
        check(badgeNormalNonEmpty && badgeAccentNonEmpty, "Overlay text stress test: >= 2000 badge (normal & accentLeading) draws across aqua & darkAqua")
        check(hintNonEmpty, "Overlay text stress test: >= 2000 bottom hint draws across aqua & darkAqua")
        check(bannerNonEmpty && recDimNonEmpty, "Overlay text stress test: >= 2000 recording banner & dimension badge draws across aqua & darkAqua")

        // 5. Real FrozenOverlayView offscreen draw test (full draw + drawLoupe + drawBadge + drawBottomHint + drawRecordingTopBanner)
        let viewW = 640, viewH = 400
        let synthImage = Renderer.bitmap(size: CGSize(width: viewW * 2, height: viewH * 2)) {
            NSColor(hex: 0x243040).setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: viewW * 2, height: viewH * 2)).fill()
            NSColor(hex: 0x34D1B2).setFill()
            NSBezierPath(rect: NSRect(x: 200, y: 160, width: 400, height: 240)).fill()
        }
        if let cg = synthImage.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let frozen = FrozenFrame(
                displayID: CGMainDisplayID(),
                frame: NSRect(x: 0, y: 0, width: viewW, height: viewH),
                image: synthImage,
                cgImage: cg
            )
            let overlay = FrozenOverlayView(
                frame: frozen,
                windows: [],
                mainDisplayHeight: CGFloat(viewH),
                mode: "area",
                purpose: .recording,
                inlineMode: false,
                autoDetectWindows: false
            )
            overlay.updateHover(globalAppKitPoint: NSPoint(x: 240, y: 200))

            var overlayDrawsNonEmpty = true
            for (appearance, isDark) in appearances {
                let rep = makeOffscreenRep(width: viewW, height: viewH)
                withFlippedOffscreenContext(rep: rep, appearance: appearance) {
                    overlay.appearance = appearance
                    overlay.draw(overlay.bounds)
                    overlay.drawLoupe(at: NSPoint(x: 240, y: 200))
                    overlay.drawBadge(leading: "Safari — Demo", trailing: "1200 × 800 px", near: NSRect(x: 80, y: 120, width: 220, height: 140), above: true, accentLeading: false, showWindowIcon: true)
                    overlay.drawBadge(leading: "1200 × 800 px", trailing: "2× Retina", near: NSRect(x: 80, y: 220, width: 220, height: 140), above: true, accentLeading: true)
                    overlay.drawBottomHint(items: [(L("拖动"), L("选择录制区域")), ("Esc", L("取消"))])
                    FrozenOverlayView.drawRecordingTopBanner(in: overlay.bounds, mode: "area", isDark: isDark)
                }
                overlayDrawsNonEmpty = overlayDrawsNonEmpty && hasNonTransparentPixels(rep)
            }
            check(overlayDrawsNonEmpty, "Real FrozenOverlayView draws full overlay, loupe, badges, hint, and banner cleanly in aqua & darkAqua")
        } else {
            check(false, "Failed to create synthetic CGImage for FrozenOverlayView draw test")
        }
    }

    private static func writeSyntheticMP4(
        to url: URL,
        width: Int,
        height: Int,
        frames: Int,
        fps: Int32,
        fillRGB: (UInt8, UInt8, UInt8)
    ) async throws {
        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height
            ]
        )
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        for i in 0..<frames {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &pb)
            if let pb {
                CVPixelBufferLockBaseAddress(pb, [])
                if let base = CVPixelBufferGetBaseAddress(pb) {
                    let bpr = CVPixelBufferGetBytesPerRow(pb)
                    let ptr = base.assumingMemoryBound(to: UInt8.self)
                    for y in 0..<height {
                        let row = ptr + y * bpr
                        for x in 0..<width {
                            let off = x * 4
                            row[off] = fillRGB.2
                            row[off + 1] = fillRGB.1
                            row[off + 2] = fillRGB.0
                            row[off + 3] = 255
                        }
                    }
                }
                CVPixelBufferUnlockBaseAddress(pb, [])
                adaptor.append(pb, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: fps))
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        if let err = writer.error {
            throw err
        }
    }
}
