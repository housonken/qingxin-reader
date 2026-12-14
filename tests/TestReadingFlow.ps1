#Requires -Version 7.2
param([Parameter(Mandatory)][string]$AppPath,[string]$LocalNewKai)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'ViewerTestSupport.ps1')

$fixtures = Join-Path $PSScriptRoot 'test-fixtures'
$book = Join-Path $fixtures 'reader\多页章节.epub'
$pdf = Join-Path $fixtures 'reader\轻阅测试文档.pdf'
$images = Join-Path $fixtures '日本語测试'
$profile = New-ViewerProfile 'reading'
$viewer = $null

function Assert-Reading([string]$Name, [string]$Expression) {
    if (!(Read-Viewer $viewer $Expression)) {
        $state = Read-Viewer $viewer 'JSON.stringify({book:bookStatus.textContent,errors:window.testErrors,toast:toast.textContent})'
        throw "$Name - $state"
    }
    Write-Host "通过 $Name"
}

function Set-ReadingSize([int]$Width,[int]$Height) {
    Invoke-ViewerProtocol $viewer 'Emulation.setDeviceMetricsOverride' @{
        width=$Width; height=$Height; deviceScaleFactor=1; mobile=$false
    } | Out-Null
    Wait-Viewer $viewer "innerWidth===$Width && innerHeight===$Height"
}

function Assert-NewKaiGlyphs([string]$Frame, [string]$Node) {
    # Computed font-family can look correct even when the glyphs actually fall back to SimSun.
    $null = Invoke-ViewerProtocol $viewer 'DOM.enable' @{}
    $null = Invoke-ViewerProtocol $viewer 'CSS.enable' @{}
    $null = Invoke-ViewerProtocol $viewer 'DOM.getDocument' @{depth=0}
    $expression = "$Frame.contentDocument.querySelector('$Node')"
    $element = Invoke-ViewerProtocol $viewer 'Runtime.evaluate' @{expression=$expression; returnByValue=$false}
    $nodeId = (Invoke-ViewerProtocol $viewer 'DOM.requestNode' @{objectId=$element.result.objectId}).nodeId
    $fonts = (Invoke-ViewerProtocol $viewer 'CSS.getPlatformFontsForNode' @{nodeId=$nodeId}).fonts
    $kai = $fonts | Where-Object { $_.glyphCount -gt 0 -and $_.familyName -match '^(方正新楷|FZ(XinKai|NewKai|XKT))' }
    if (!$kai -or (($embeddedKai -or $LocalNewKai) -and !$kai.isCustomFont)) {
        throw "方正新楷体未实际绘制中文，使用了 $($fonts.familyName -join ', ')"
    }
    Write-Host "通过 $Frame 正文字形使用 $($kai.familyName)"
}

try {
    $embeddedKai = [bool]([Reflection.Assembly]::Load([IO.File]::ReadAllBytes($AppPath)).GetManifestResourceNames() -match '^QingYueViewer\.FZNewKai\.(ttf|otf)$')
    if ($LocalNewKai) {
        $privateFonts = Join-Path (Split-Path -Parent $profile.Settings) 'Fonts'
        New-Item -ItemType Directory -Path $privateFonts | Out-Null
        Copy-Item -LiteralPath $LocalNewKai -Destination (Join-Path $privateFonts 'FZXKTJW.TTF')
    }
    $viewer = Start-TestViewer $AppPath $profile $book
    Set-ReadingSize 1200 740
    Wait-Viewer $viewer 'bookScroll.querySelector("iframe")?.contentDocument?.body?.innerText?.includes("段落")'
    Read-Viewer $viewer @'
window.hasReadingFonts=(frame,chinese='SimSun',latin='Times New Roman')=>{
  const doc=frame.contentDocument;
  const nodes=doc.querySelectorAll('body, h1, p:first-of-type, #mixed span, #mixed em');
  return nodes.length>=2&&[...nodes].every(node=>{
    const fonts=doc.defaultView.getComputedStyle(node).fontFamily.replace(/"/g,'').split(/,\s*/);
    return fonts[0]===latin&&fonts[1]===chinese;
  });
};
window.setReadingFonts=(chinese,latin)=>{
  bookChineseFont.value=chinese;bookChineseFont.dispatchEvent(new Event('change'));
  bookLatinFont.value=latin;bookLatinFont.dispatchEvent(new Event('change'));
};
'@ | Out-Null
    Assert-Reading 'EPUB 滚动模式覆盖书内指定的正文字体' 'hasReadingFonts(bookScroll.querySelector("iframe"))'
    Read-Viewer $viewer 'bookFormat.click()' | Out-Null
    Assert-Reading '宽窗口可打开中西文字体选择及预览' 'bookFontPreview.clientWidth>0&&bookChineseFont.clientWidth>0&&bookLatinFont.clientWidth>0&&bookChineseFont.options.length>2&&bookLatinFont.options.length>1'
    Wait-Viewer $viewer '!bookChineseFont.querySelector("[data-loading]")'
    $hasNewKai = Read-Viewer $viewer '[...bookChineseFont.options].some(o=>o.value==="FZNewKai"&&!o.disabled)'
    if (($embeddedKai -or $LocalNewKai) -and !$hasNewKai) { throw '方正新楷体未能加载。' }
    if ($hasNewKai) {
        Read-Viewer $viewer 'setReadingFonts("FZNewKai","Times New Roman")' | Out-Null
        Assert-NewKaiGlyphs 'bookScroll.querySelector("iframe")' '#mixed span'
    } else {
        Assert-Reading '明确显示未安装方正新楷体' '[...bookChineseFont.options].some(o=>o.value==="FZNewKai"&&o.disabled&&o.text.includes("未安装"))'
    }
    Read-Viewer $viewer 'setReadingFonts("KaiTi","Georgia")' | Out-Null
    Assert-Reading '滚动模式切换字体覆盖行内样式并同步预览' 'hasReadingFonts(bookScroll.querySelector("iframe"),"KaiTi","Georgia")&&getComputedStyle(bookFontPreview).fontFamily.startsWith("Georgia, KaiTi")'
    Read-Viewer $viewer 'bookFontReset.click();bookFormat.click()' | Out-Null
    Assert-Reading '恢复默认字体' 'hasReadingFonts(bookScroll.querySelector("iframe"))&&bookFontReset.disabled'
    # Check the visible words, not just the counter. A page turn used to leave the first column on screen.
    Read-Viewer $viewer @'
window.testErrors=[];
window.addEventListener('error',e=>testErrors.push(e.message));
window.addEventListener('unhandledrejection',e=>testErrors.push(String(e.reason)));
window.visibleLines=()=>{
  const frame=document.getElementById('bookPageFrame');
  return [...frame.contentDocument.querySelectorAll("p")].filter(node=>{
    const r=node.getBoundingClientRect();
    return r.left>=0&&r.left<frame.clientWidth&&r.top>=0&&r.top<frame.clientHeight;
  }).map(n=>n.id);
};
window.pressKey=(target,key)=>target.dispatchEvent(new KeyboardEvent("keydown",{key,bubbles:true,cancelable:true}));
bookPagedMode.click();
'@ | Out-Null
    Wait-Viewer $viewer 'visibleLines().includes("line1")&&bookStatus.textContent.includes("第一章 开始")'
    Assert-Reading 'EPUB 翻页模式应用中英文字体并保留斜体' 'hasReadingFonts(bookPageFrame)&&getComputedStyle(bookPageFrame.contentDocument.querySelector("#mixed em")).fontStyle==="italic"'
    if ($hasNewKai) {
        Read-Viewer $viewer 'setReadingFonts("FZNewKai","Times New Roman")' | Out-Null
        Assert-NewKaiGlyphs 'bookPageFrame' '#mixed span'
        Read-Viewer $viewer 'bookFontReset.click()' | Out-Null
    }
    Assert-Reading '第一页禁止向前翻' 'bookPrev.disabled&&!bookNext.disabled'
    Read-Viewer $viewer 'window.firstLines=visibleLines();bookNext.click()' | Out-Null
    Assert-Reading '翻页后正文可见且段落连续' 'visibleLines().length>0&&Number(visibleLines()[0].slice(4))===Number(firstLines.at(-1).slice(4))+1'
    Read-Viewer $viewer 'pressKey(bookPageFrame.contentDocument.body,"ArrowLeft")' | Out-Null
    Assert-Reading '正文获得焦点后可以向前翻页' 'visibleLines().join()===firstLines.join()'
    $page = Read-Viewer $viewer 'bookPageFrame.getBoundingClientRect().toJSON()'
    foreach ($eventType in 'mousePressed','mouseReleased') {
        Invoke-ViewerProtocol $viewer 'Input.dispatchMouseEvent' @{
            type=$eventType; x=($page.right-6); y=($page.y+100); button='left'; clickCount=1
        } | Out-Null
    }
    Wait-Viewer $viewer '!visibleLines().includes("line1")&&document.activeElement===bookPageFrame'
    foreach ($eventType in 'keyDown','keyUp') {
        Invoke-ViewerProtocol $viewer 'Input.dispatchKeyEvent' @{type=$eventType;key='ArrowLeft';code='ArrowLeft'} | Out-Null
    }
    Wait-Viewer $viewer 'visibleLines().includes("line1")'
    Assert-Reading '点击页边后用键盘回到同一页' 'visibleLines().join()===firstLines.join()&&!document.body.classList.contains("immersive")'
    Read-Viewer $viewer 'pressKey(bookPageFrame.contentDocument.body,"ArrowRight");bookSearch.click();searchInput.value="1－63";pressKey(searchInput,"ArrowLeft")' | Out-Null
    Assert-Reading '输入框的方向键不会翻页' 'bookStatus.textContent.includes("· 2/")&&!visibleLines().includes("line1")'
    Read-Viewer $viewer 'searchGo.click();document.querySelector(".search-result").click()' | Out-Null
    Wait-Viewer $viewer 'visibleLines().includes("line63")'
    Assert-Reading '跨行内标签搜索并高亮匹配文字' 'Array.from(bookPageFrame.contentWindow.CSS.highlights.get("reader-hit"))[0].toString()==="1－63"'
    Read-Viewer $viewer 'bookFontIn.click();bookLine.value="2.1";bookLine.dispatchEvent(new Event("change"))' | Out-Null
    Assert-Reading '修改排版保留命中的段落' 'visibleLines().includes("line63")'
    Set-ReadingSize 580 430
    Wait-Viewer $viewer 'bookPageFrame.clientWidth<580&&visibleLines().includes("line63")'
    Read-Viewer $viewer 'bookFormat.click()' | Out-Null
    Assert-Reading '窄窗口排版及全屏按钮均可用' 'bookFullscreen.getBoundingClientRect().right<=innerWidth&&bookWidth.clientWidth>0&&bookLine.clientWidth>0'
    Read-Viewer $viewer 'setReadingFonts("KaiTi","Georgia");pressKey(bookChineseFont,"ArrowRight")' | Out-Null
    Assert-Reading '翻页时换字体和在下拉框按方向键保留命中段落' 'visibleLines().includes("line63")&&hasReadingFonts(bookPageFrame,"KaiTi","Georgia")&&bookLatinFont.getBoundingClientRect().right<=innerWidth'
    Read-Viewer $viewer 'pressKey(document.body,"Escape");bookContinuousMode.click()' | Out-Null
    Wait-Viewer $viewer '(()=>{const f=bookScroll.querySelector("iframe"),n=f?.contentDocument?.getElementById("line63");if(!n)return false;const y=f.getBoundingClientRect().top+n.getBoundingClientRect().top;return y>0&&y<innerHeight})()'
    Set-ReadingSize 1200 740
    Assert-Reading '切到滚动模式后沿用所选字体' 'hasReadingFonts(bookScroll.querySelector("iframe"),"KaiTi","Georgia")'
    Read-Viewer $viewer 'bookFontReset.click()' | Out-Null
    Assert-Reading '恢复默认字体保留字号与行距' 'fontSize.textContent==="20"&&bookLine.value==="2.1"'
    Read-Viewer $viewer 'bookPagedMode.click()' | Out-Null
    Wait-Viewer $viewer 'visibleLines().includes("line63")'
    Read-Viewer $viewer 'bookToc.click();tocBody.children[1].click()' | Out-Null
    Wait-Viewer $viewer 'visibleLines().includes("line1")&&bookStatus.textContent.includes("第二章 继续")'
    Read-Viewer $viewer 'bookPrev.click()' | Out-Null
    Wait-Viewer $viewer 'visibleLines().includes("line72")&&bookStatus.textContent.includes("第一章 开始")'
    Assert-Reading '回退到上章末页时保存实际页码' 'readPendingDocumentProgress().progress.page>0&&readPendingDocumentProgress().progress.page<72'
    Read-Viewer $viewer 'bookNext.click();bookNext.click();bookNext.click()' | Out-Null
    Wait-Viewer $viewer 'bookStatus.textContent.includes("· 3/")&&bookStatus.textContent.includes("第二章 继续")'
    Assert-Reading '连续跨章翻页后显示新章第三页' 'visibleLines().length>0&&!visibleLines().includes("line1")'
    Read-Viewer $viewer 'window.savedLines=visibleLines();bookHome.click()' | Out-Null
    Open-TestDrop $viewer @($book)
    Wait-Viewer $viewer 'visibleLines().join()===savedLines.join()&&bookStatus.textContent.includes("第二章 继续")'
    Assert-Reading '重开后恢复正文，清空旧搜索' 'searchInput.value===""&&searchResults.childElementCount===0'

    $invalid = Join-Path $profile.Home '损坏的文件.epub'
    [IO.File]::WriteAllText($invalid,'not an epub')
    Open-TestDrop $viewer @($invalid)
    Wait-Viewer $viewer 'toast.textContent.includes("无法打开电子书")'
    Read-Viewer $viewer 'bookNext.click()' | Out-Null
    Open-TestDrop $viewer @($pdf)
    Wait-Viewer $viewer 'pdfContinuous.children.length===3'
    if ((Read-TestSettings $profile).documentProgress[$book].page -ne 3) { throw '打开损坏文件后丢失原书的进度' }
    Read-Viewer $viewer 'pdfSingleMode.click();for(let i=0;i<5;i++)pdfZoomIn.click();pdfPageInput.focus();pressKey(pdfPageInput,"ArrowRight")' | Out-Null
    Wait-Viewer $viewer 'pdfSingleCanvas.width>1300'
    Assert-Reading '放大 PDF 后能看到左上角且页码编辑不翻页' 'pdfPageInput.value==="1"&&pdfSingleCanvas.getBoundingClientRect().left>=0&&pdfSingleCanvas.getBoundingClientRect().top>=pdfSingle.getBoundingClientRect().top'
    Open-TestDrop $viewer @($images)
    Wait-Viewer $viewer 'continuous.children.length===3&&[...continuous.children].every(i=>i.naturalWidth>0)'
    Read-Viewer $viewer 'continuousWrap.scrollTop=continuousWrap.scrollHeight;window.centerFile=document.elementFromPoint(innerWidth/2,continuousWrap.getBoundingClientRect().top+continuousWrap.clientHeight/2).alt;singleMode.click()' | Out-Null
    Assert-Reading '单图模式显示当前正在浏览的图片' 'centerFile&&singleMeta.textContent.includes(centerFile)'
    Read-Viewer $viewer 'slideshow.click()' | Out-Null
    Open-TestDrop $viewer @($book)
    Wait-Viewer $viewer 'bookName.textContent==="多页章节"'
    Assert-Reading '切换到书籍后释放图片并停止播放' '!slideshow.classList.contains("active")&&!singleImage.hasAttribute("src")&&continuous.childElementCount===0'
    $novel = Join-Path $profile.Home '长文.txt'
    $chapters = 1..120 | ForEach-Object { "第${_}章 长文本`n`n" + ("这里是第${_}章的中文内容，用于检查换行、分页和阅读位置。" * 130) }
    [IO.File]::WriteAllText($novel,($chapters -join "`n`n"))
    Open-TestDrop $viewer @($novel)
    Wait-Viewer $viewer 'bookName.textContent==="长文"&&tocBody.children.length===120'
    Read-Viewer $viewer 'bookContinuousMode.click();bookToc.click();tocBody.children[89].click()' | Out-Null
    Wait-Viewer $viewer 'bookScroll.children[89].firstChild?.contentDocument?.body?.innerText?.includes("第90章")&&bookScroll.children[88].firstChild?.contentDocument?.body?.innerText?.includes("第89章")'
    Assert-Reading '跳转到第 90 章时前一章加载不挤走标题' 'bookScroll.children[89].getBoundingClientRect().top>=bookScroll.getBoundingClientRect().top&&bookScroll.children[89].getBoundingClientRect().top<150&&bookScroll.querySelectorAll("iframe").length<20'
    Assert-Reading 'TXT 滚动模式应用中英文字体' 'hasReadingFonts(bookScroll.children[89].firstChild)'
    Read-Viewer $viewer 'bookPagedMode.click()' | Out-Null
    Wait-Viewer $viewer 'bookStatus.textContent.includes("· 1/")&&bookPageFrame.contentDocument.body.innerText.includes("第90章")'
    Assert-Reading 'TXT 翻页模式应用中英文字体' 'hasReadingFonts(bookPageFrame)'
    if ($hasNewKai) {
        Read-Viewer $viewer 'setReadingFonts("FZNewKai","Times New Roman")' | Out-Null
        Assert-NewKaiGlyphs 'bookPageFrame' 'p'
        Read-Viewer $viewer 'bookFontReset.click()' | Out-Null
    }
    Read-Viewer $viewer 'bookNext.click();bookNext.click();window.offset90=readPendingDocumentProgress().progress.position.offset;bookFontIn.click()' | Out-Null
    Assert-Reading '单个长段落内的翻页按字符保存位置' 'offset90>100&&readPendingDocumentProgress().progress.position.offset===offset90'
    Read-Viewer $viewer 'setReadingFonts("KaiTi","Georgia")' | Out-Null
    Assert-Reading '长篇 TXT 改字体保留字符位置' 'hasReadingFonts(bookPageFrame,"KaiTi","Georgia")&&readPendingDocumentProgress().progress.position.offset===offset90'
    $mixed = Join-Path $profile.Home '新书.txt'
    [IO.File]::WriteAllText($mixed,"清风明月 Reading 123")
    Open-TestDrop $viewer @($mixed)
    Wait-Viewer $viewer 'bookName.textContent==="新书"&&bookPageFrame.contentDocument?.body?.innerText.includes("清风")'
    Assert-Reading '新书使用最近一次选择的字体' 'hasReadingFonts(bookPageFrame,"KaiTi","Georgia")'
    Read-Viewer $viewer 'bookFontReset.click();bookHome.click()' | Out-Null
    Open-TestDrop $viewer @($novel)
    Wait-Viewer $viewer 'bookPageFrame.contentDocument?.body?.innerText.includes("第90章")'
    Assert-Reading '重新打开保留单本书的字体及阅读位置' 'hasReadingFonts(bookPageFrame,"KaiTi","Georgia")&&bookChineseFont.value==="KaiTi"&&bookLatinFont.value==="Georgia"'
    Assert-Reading '阅读过程中无脚本错误' 'testErrors.length===0'
} finally {
    Clear-ViewerTests
}
