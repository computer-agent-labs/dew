#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import Foundation

/// The SF Symbol names the twin's outline tables cover (macOS 26): the
/// pixel-symbols suite's dump lays every one out at every weight and size (PixelSymbolsSuite.swift).
enum PixelSymbolsNames {
  static let all: [String] = """
    0.circle 0.circle.fill 0.square.fill 1.circle 1.circle.fill 1.magnifyingglass 1.square.fill 10.circle
    10.circle.fill 10.square.fill 11.circle 11.circle.fill 11.square.fill 12.circle 12.circle.fill 12.square.fill
    13.circle 13.circle.fill 13.square.fill 14.circle 14.circle.fill 14.square.fill 15.circle 15.circle.fill
    15.square.fill 16.circle 16.circle.fill 16.square.fill 17.circle 17.circle.fill 17.square.fill 18.circle
    18.circle.fill 18.square.fill 19.circle 19.circle.fill 19.square.fill 2.circle 2.circle.fill 2.square.fill
    20.circle 20.circle.fill 20.square.fill 21.circle 21.circle.fill 21.square.fill 22.circle 22.circle.fill
    22.square.fill 23.circle 23.circle.fill 23.square.fill 24.circle 24.circle.fill 24.square.fill 25.circle
    25.circle.fill 25.square.fill 26.circle 26.circle.fill 26.square.fill 27.circle 27.circle.fill 27.square.fill
    28.circle 28.circle.fill 28.square.fill 29.circle 29.circle.fill 29.square.fill 3.circle 3.circle.fill
    3.square.fill 30.circle 30.circle.fill 30.square.fill 31.circle 31.circle.fill 31.square.fill 32.circle
    32.circle.fill 32.square.fill 33.circle 33.circle.fill 33.square.fill 34.circle 34.circle.fill 34.square.fill
    35.circle 35.circle.fill 35.square.fill 36.circle 36.circle.fill 36.square.fill 37.circle 37.circle.fill
    37.square.fill 38.circle 38.circle.fill 38.square.fill 39.circle 39.circle.fill 39.square.fill 4.circle
    4.circle.fill 4.square.fill 40.circle 40.circle.fill 40.square.fill 41.circle 41.circle.fill 41.square.fill
    42.circle 42.circle.fill 42.square.fill 43.circle 43.circle.fill 43.square.fill 44.circle 44.circle.fill
    44.square.fill 45.circle 45.circle.fill 45.square.fill 46.circle 46.circle.fill 46.square.fill 47.circle
    47.circle.fill 47.square.fill 48.circle 48.circle.fill 48.square.fill 49.circle 49.circle.fill 49.square.fill
    5.circle 5.circle.fill 5.square.fill 50.circle 50.circle.fill 50.square.fill 6.circle 6.circle.fill 6.square.fill
    7.circle 7.circle.fill 7.square.fill 8.circle 8.circle.fill 8.square.fill 9.circle 9.circle.fill 9.square.fill a
    a.circle a.circle.fill a.square.fill abc ac airplane alarm.fill alt ant.fill antenna.radiowaves.left.and.right app
    app.badge app.connected.to.app.below.fill app.fill apple.logo apple.terminal.fill applelogo applescript archivebox
    archivebox.fill arrow.clockwise arrow.clockwise.icloud.fill arrow.down arrow.down.circle arrow.down.circle.fill
    arrow.down.right arrow.down.right.and.arrow.up.left arrow.down.square arrow.down.to.line arrow.down.to.line.alt
    arrow.left arrow.left.and.right arrow.left.arrow.right arrow.left.square arrow.left.to.line.alt arrow.right
    arrow.right.circle.fill arrow.right.square arrow.right.to.line.alt arrow.triangle.2.circlepath
    arrow.triangle.2.circlepath.circle.fill arrow.triangle.branch arrow.triangle.merge arrow.triangle.pull
    arrow.turn.down.right arrow.up arrow.up.and.down.and.arrow.left.and.right arrow.up.arrow.down
    arrow.up.backward.and.arrow.down.forward arrow.up.forward.app arrow.up.forward.app.fill arrow.up.left
    arrow.up.left.and.arrow.down.right arrow.up.right.square arrow.up.square arrow.up.to.line arrow.up.to.line.alt
    arrow.uturn.backward arrow.uturn.backward.circle arrow.uturn.backward.square arrow.uturn.left arrow.uturn.right
    arrowshape.down.fill arrowshape.right.circle.fill arrowshape.turn.up.backward.fill arrowshape.up.fill
    arrowtriangle.down.fill arrowtriangle.right.fill asterisk at atom b.circle b.circle.fill b.square.fill
    backward.fill bag bag.fill basket basket.fill bed.double.fill bell bell.badge.fill bell.circle.fill bell.fill
    bell.slash bell.slash.fill bicycle bold bolt bolt.fill book book.closed book.fill bookmark bookmark.fill
    books.vertical books.vertical.fill brain.head.profile briefcase briefcase.fill bubble.left
    bubble.left.and.bubble.right bubble.left.and.text.bubble.right bubble.left.fill building.2.fill
    building.columns.fill c.circle c.circle.fill c.square.fill cable.connector calendar calendar.badge.plus camera
    camera.fill car.fill cart cart.fill case cat character.bubble.fill character.cursor.ibeam chart.bar chart.bar.fill
    chart.line.uptrend.xyaxis chart.pie.fill chart.xyaxis.line checklist checkmark checkmark.circle
    checkmark.circle.fill checkmark.seal.fill checkmark.shield checkmark.shield.fill checkmark.square.fill chevron.down
    chevron.left chevron.left.forwardslash.chevron.right chevron.right chevron.up chevron.up.chevron.down circle
    circle.circle circle.circle.fill circle.dashed circle.dotted circle.fill circle.lefthalf.filled circle.slash clear
    clipboard clipboard.fill clock clock.arrow.2.circlepath clock.arrow.circlepath clock.fill cloud cloud.circle.fill
    cloud.fill command control cpu cpu.fill creditcard creditcard.and.123 creditcard.fill crop cross cross.case.fill
    cup.and.saucer.fill cursorarrow cursorarrow.click cursorarrow.rays cylinder.split.1x2 d.circle d.circle.fill
    d.square.fill delete.left delete.right desktopcomputer display doc doc.badge.gearshape doc.badge.gearshape.fill
    doc.badge.plus doc.fill doc.on.clipboard doc.on.clipboard.fill doc.on.doc doc.plaintext doc.plaintext.fill doc.text
    doc.text.fill doc.text.magnifyingglass document dollarsign dollarsign.arrow.circlepath dollarsign.circle.fill drop
    drop.fill dumbbell.fill e.circle e.circle.fill e.square.fill ellipses.bubble.fill ellipsis ellipsis.bubble
    ellipsis.bubble.fill ellipsis.circle.fill envelope envelope.fill environments escape exclamationmark
    exclamationmark.arrow.circlepath exclamationmark.bubble exclamationmark.bubble.fill exclamationmark.circle
    exclamationmark.circle.fill exclamationmark.octagon.fill exclamationmark.triangle exclamationmark.triangle.fill
    externaldrive.fill eye eye.circle.fill eye.fill eye.slash eye.slash.fill eyeglasses eyes f.circle f.circle.fill
    f.square.fill face.smiling figure.run film film.fill fish fish.fill flag flag.fill flame flame.fill flask
    flask.fill fn folder folder.badge.gearshape folder.badge.minus folder.badge.plus folder.badge.questionmark
    folder.fill folder.fill.badge.plus fork.knife forward forward.fill function g.circle g.circle.fill g.square.fill
    gamecontroller.fill gauge.with.needle gearshape gearshape.fill gift gift.fill globe globe.americas.fill
    globe.europe.africa.fill graduationcap.fill grid gyroscope h.circle h.circle.fill h.square.fill hammer.circle.fill
    hammer.fill hand.point.up.left.fill hand.raised hand.raised.circle.fill hand.raised.fill hand.tap hand.tap.fill
    hand.wave.fill hare.fill headphones heart heart.fill highlighter hourglass house house.fill i.circle i.circle.fill
    i.square.fill icloud icloud.and.arrow.down icloud.slash info info.circle info.circle.fill iphone
    iphone.radiowaves.left.and.right j.circle j.circle.fill j.square.fill k k.circle k.circle.fill k.square.fill key
    key.fill key.horizontal key.horizontal.fill key.icloud key.icloud.fill key.slash keyboard keyboard.fill kph
    l.circle l.circle.fill l.square.fill ladybug.fill laptopcomputer leaf leaf.fill left level lightbulb lightbulb.fill
    lightbulb.slash line.3.crossed.swirl.circle.fill line.3.horizontal link link.circle.fill list.bullet
    list.bullet.rectangle list.number location location.fill location.north.fill lock lock.circle.fill lock.doc
    lock.fill lock.open lock.open.fill lock.rectangle.stack lock.rotation lock.shield.fill
    lock.trianglebadge.exclamationmark.fill m.circle m.circle.fill m.square.fill macwindow macwindow.badge.plus
    macwindow.on.rectangle magnifyingglass magnifyingglass.circle.fill mail map map.fill mappin.and.ellipse megaphone
    megaphone.fill memories menubar.arrow.up.rectangle message mic mic.fill mic.slash.fill microphone minus
    minus.circle minus.circle.fill minus.magnifyingglass moon moon.fill moon.stars moon.zzz mouth mph multiply
    multiply.circle.fill music.note music.note.list n.circle n.circle.fill n.square.fill network newspaper nosign note
    note.text number numbers o.circle o.circle.fill o.square.fill option p.circle p.circle.fill p.square.fill
    paintbrush.fill paintbrush.pointed.fill paintpalette paintpalette.fill paperclip paperplane paperplane.fill
    paragraph party.popper.fill pause.circle pause.circle.fill pause.fill pawprint.fill pencil percent person person.2
    person.2.circle person.2.fill person.3.fill person.badge.key.fill person.circle person.circle.fill
    person.crop.circle person.crop.circle.badge.checkmark person.crop.circle.badge.exclamationmark
    person.crop.circle.badge.plus person.crop.circle.badge.questionmark person.crop.circle.badge.xmark
    person.crop.circle.fill person.crop.circle.fill.badge.plus person.crop.square.filled.and.at.rectangle.fill
    person.fill person.line.dotted.person.fill phone phone.fill photo photo.badge.plus.fill photo.fill
    photo.on.rectangle.angled pianokeys pill pills.fill pin pin.fill pin.slash pip pip.enter pip.exit play play.circle
    play.fill play.rectangle play.slash plus plus.app.fill plus.bubble plus.circle.fill plus.magnifyingglass
    plus.rectangle.on.folder plus.square plus.square.on.square printer.fill puzzlepiece.extension
    puzzlepiece.extension.fill puzzlepiece.fill q.circle q.circle.fill q.square.fill qrcode questionmark
    questionmark.bubble questionmark.bubble.fill questionmark.circle questionmark.circle.fill quote.opening r.circle
    r.circle.fill r.square.fill radio rays receipt record.circle.fill rectangle.2.swap rectangle.3.group
    rectangle.badge.xmark rectangle.inset.fill rectangle.inset.filled.badge.record rectangle.inset.filled.on.rectangle
    rectangle.inset.topleft.filled rectangle.lefthalf.inset.fill rectangle.lefthalf.inset.fill.arrow.left
    rectangle.on.rectangle rectangle.on.rectangle.slash rectangle.portrait.and.arrow.right
    rectangle.righthalf.inset.fill rectangle.righthalf.inset.fill.arrow.right rectangle.righthalf.inset.filled
    rectangle.rightthird.inset.fill rectangle.rightthird.inset.filled rectangle.split.2x1 rectangle.split.2x1.fill
    rectangle.stack return right ruler s.circle s.circle.fill s.square.fill safari safari.fill scalemass scissors scope
    scroll seal.fill shadow shield shield.checkerboard shield.fill shield.slash shift shippingbox shippingbox.fill
    shuffle sidebar.left sidebar.right signature signpost.right.fill sleep slider.horizontal.3
    slider.horizontal.below.rectangle smoke snowflake space sparkle sparkles sparkles.rectangle.stack speaker.slash.fill
    speaker.wave.2.fill speaker.wave.3.fill sportscourt.fill square square.2.stack.3d square.3.layers.3d
    square.and.arrow.down square.and.arrow.down.on.square.fill square.and.arrow.up square.and.arrow.up.fill
    square.and.pencil square.dashed square.fill square.grid.2x2 square.grid.2x2.fill square.grid.3x2
    square.grid.3x2.fill square.grid.3x3.fill square.on.circle.fill square.on.square square.split.2x1 square.stack
    square.stack.3d.up square.stack.3d.up.fill stairs star star.fill stethoscope stop stop.circle stop.circle.fill
    stop.fill storefront suitcase sum sun.and.horizon.fill sun.horizon.fill sun.max sun.max.fill swift t.circle
    t.circle.fill t.square.fill table tablecells tag tag.fill takeoutbag.and.cup.and.straw.fill target terminal
    terminal.fill text.alignleft text.bubble text.cursor text.magnifyingglass text.page text.viewfinder textbox
    textformat thermometer.medium ticket ticket.fill timer tornado tortoise.fill touchid translate trash
    trash.circle.fill trash.fill tray tray.and.arrow.down tray.and.arrow.down.fill tray.and.arrow.up
    tray.and.arrow.up.fill tray.fill tray.full tray.full.fill tree triangle triangle.fill trophy.fill tshirt.fill tv
    tv.fill u.circle u.circle.fill u.square.fill v.circle v.circle.fill v.square.fill video video.badge.plus
    video.circle.fill video.fill viewfinder w.circle w.circle.fill w.square.fill wake wallet.pass.fill wand.and.rays
    wand.and.stars wand.and.stars.inverse waveform wrench.and.screwdriver.fill x.circle x.circle.fill x.square.fill
    xmark xmark.circle.fill xmark.rectangle xmark.square.fill y.circle y.circle.fill y.square.fill z.circle
    z.circle.fill z.square.fill zzz
    """.split(whereSeparator: \.isWhitespace).map(String.init)
}
