import { GitApi, GitCommit, GitDetail, GitFileChange, gitErrorText } from '../common/GitProtocol';
import { pasteboard } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const PAGE: number = 50;

function relTime(seconds: number): string {
  if (seconds <= 0) {
    return '';
  }
  const now: number = Math.floor(Date.now() / 1000);
  const d: number = now - seconds;
  if (d < 60) {
    return 'now';
  }
  if (d < 3600) {
    return Math.floor(d / 60).toString() + 'm';
  }
  if (d < 86400) {
    return Math.floor(d / 3600).toString() + 'h';
  }
  if (d < 86400 * 30) {
    return Math.floor(d / 86400).toString() + 'd';
  }
  const date: Date = new Date(seconds * 1000);
  return (date.getMonth() + 1).toString() + '/' + date.getDate().toString();
}

function statusText(status: string): string {
  if (status === 'A') {
    return 'added';
  }
  if (status === 'M') {
    return 'modified';
  }
  if (status === 'D') {
    return 'deleted';
  }
  if (status === 'R') {
    return 'renamed';
  }
  if (status === 'C') {
    return 'copied';
  }
  return status;
}

@Component
export struct GitPane {
  @StorageLink('uiFontFamily') uiFontFamily: string = 'HarmonyOS Sans';
  @Prop @Watch('onRepoChanged') repo: string = '';
  // Opening a file's diff is the page's job: it creates the tab.
  onOpenDiff: (repo: string, commit: string, path: string) => void
    = (repo: string, commit: string, path: string) => {};

  @State commits: GitCommit[] = [];
  @State loading: boolean = false;
  @State problem: string = '';
  @State hasMore: boolean = true;
  @State selected: number = -1;
  @State detailBody: string = '';
  @State detailFiles: GitFileChange[] = [];

  aboutToAppear(): void {
    this.reload();
  }

  onRepoChanged(): void {
    this.reload();
  }

  private reload(): void {
    this.commits = [];
    this.hasMore = true;
    this.selected = -1;
    this.detailBody = '';
    this.detailFiles = [];
    this.problem = '';
    this.loadPage();
  }

  private loadPage(): void {
    if (this.loading || !this.hasMore || this.repo.length === 0) {
      return;
    }
    this.loading = true;
    GitApi.log(this.repo, this.commits.length, PAGE).then((page: GitCommit[]) => {
      hilog.info(0x0000, 'ORStudio', 'git %{public}s: %{public}d commits',
        this.repo, page.length);
      const merged: GitCommit[] = this.commits.slice();
      for (const c of page) {
        merged.push(c);
      }
      this.commits = merged;
      this.hasMore = page.length === PAGE;
      this.loading = false;
      // Show the newest commit straight away: the detail panel is what the
      // tab is for, and it makes the first click unnecessary.
      if (this.selected < 0 && merged.length > 0) {
        this.show(0);
      }
    }).catch((e: Object) => {
      this.loading = false;
      this.problem = gitErrorText(e);
    });
  }

  private show(index: number): void {
    this.selected = index;
    const c: GitCommit = this.commits[index];
    this.detailBody = 'loading...';
    this.detailFiles = [];
    GitApi.detail(this.repo, c.hash).then((d: GitDetail) => {
      this.detailBody = d.body;
      this.detailFiles = d.files;
    }).catch((e: Object) => {
      this.detailBody = gitErrorText(e);
    });
  }

  @Builder DetailView() {
    Column() {
      Row() {
        Text(this.selected >= 0 ? this.commits[this.selected].short() : '')
          .fontSize(12)
          .fontColor('#E0E0E0')
          .fontFamily('monospace')
        Text(this.selected >= 0 ? this.commits[this.selected].author : '').fontFamily(this.uiFontFamily)
          .fontSize(11)
          .fontColor('#909090')
          .margin({ left: 10 })
          .layoutWeight(1)
        if (this.selected >= 0) {
          Text('copy hash').fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor('#80A0C0')
            .onClick(() => {
              const c: GitCommit = this.commits[this.selected];
              this.copy(c.hash);
            })
        }
      }
      .width('100%')
      .padding({ left: 10, right: 10, top: 6, bottom: 6 })
      .backgroundColor('#252526')

      Scroll() {
        Column() {
          Text(this.detailBody).fontFamily(this.uiFontFamily)
            .fontSize(12)
            .fontColor('#D0D0D0')
            .width('100%')
            .padding({ left: 10, right: 10, top: 8, bottom: 8 })
          Text('tap a file to see its diff').fontFamily(this.uiFontFamily)
            .fontSize(10)
            .fontColor('#707070')
            .padding({ left: 10, top: 2, bottom: 2 })
          ForEach(this.detailFiles, (f: GitFileChange) => {
            Row() {
              Text(f.status).fontFamily(this.uiFontFamily)
                .fontSize(11)
                .fontColor('#C0A060')
                .width(16)
              Text(f.path).fontFamily(this.uiFontFamily)
                .fontSize(12)
                .fontColor('#C0D0E0')
                .layoutWeight(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text(statusText(f.status)).fontFamily(this.uiFontFamily)
                .fontSize(10)
                .fontColor('#707070')
              Text('\u203A').fontFamily(this.uiFontFamily)
                .fontSize(13)
                .fontColor('#707070')
                .margin({ left: 6 })
            }
            .width('100%')
            .padding({ left: 10, right: 10, top: 3, bottom: 3 })
            .onClick(() => {
              if (this.selected >= 0) {
                this.onOpenDiff(this.repo, this.commits[this.selected].hash, f.path);
              }
            })
          }, (f: GitFileChange) => f.path + f.status)
        }
        .width('100%')
      }
      .layoutWeight(1)
      .align(Alignment.TopStart)
    }
    .width('100%')
    .height('100%')
  }

  private copy(text: string): void {
    // Best effort: copying a hash is a convenience, not a reason to fail.
    try {
      const data: pasteboard.PasteData =
        pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setData(data).then(() => {}).catch(() => {});
    } catch (e) {
      // Ignore.
    }
  }

  build() {
    Row() {
      Column() {
        Row() {
          Text(this.repo).fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor('#909090')
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text('refresh').fontFamily(this.uiFontFamily)
            .fontSize(11)
            .fontColor('#80A0C0')
            .onClick(() => {
              this.reload();
            })
        }
        .width('100%')
        .padding({ left: 10, right: 10, top: 4, bottom: 4 })
        .backgroundColor('#252526')

        if (this.problem.length > 0) {
          Text(this.problem).fontFamily(this.uiFontFamily)
            .fontSize(12)
            .fontColor('#FF8080')
            .padding(10)
        }

        List() {
          ForEach(this.commits, (c: GitCommit, index: number) => {
            ListItem() {
              Column() {
                Row() {
                  Text(c.short())
                    .fontSize(11)
                    .fontColor('#808080')
                    .fontFamily('monospace')
                  if (c.refs.length > 0) {
                    Text(c.refs).fontFamily(this.uiFontFamily)
                      .fontSize(9)
                      .fontColor('#60A060')
                      .margin({ left: 6 })
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                      .layoutWeight(1)
                  } else {
                    Blank()
                  }
                  Text(relTime(c.time)).fontFamily(this.uiFontFamily)
                    .fontSize(9)
                    .fontColor('#707070')
                }
                .width('100%')
                Text(c.subject).fontFamily(this.uiFontFamily)
                  .fontSize(12)
                  .fontColor('#D0D0D0')
                  .maxLines(2)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                  .width('100%')
                Text(c.author).fontFamily(this.uiFontFamily)
                  .fontSize(10)
                  .fontColor('#808080')
                  .width('100%')
              }
              .width('100%')
              .alignItems(HorizontalAlign.Start)
              .padding({ left: 10, right: 10, top: 5, bottom: 5 })
              .backgroundColor(this.selected === index ? '#37373D' : '#1E1E1E')
            }
            .onClick(() => {
              this.show(index);
            })
          }, (c: GitCommit) => c.hash)
          if (this.loading || this.hasMore) {
            ListItem() {
              Text(this.loading ? 'loading...' : 'scroll for more').fontFamily(this.uiFontFamily)
                .fontSize(10)
                .fontColor('#707070')
                .padding(8)
            }
          }
        }
        .layoutWeight(1)
        .width('100%')
        .onReachEnd(() => {
          this.loadPage();
        })
      }
      .width('55%')
      .height('100%')
      .border({ width: { right: 1 }, color: '#2B2B2B' })

      Column() {
        if (this.selected >= 0) {
          this.DetailView()
        } else {
          Text('select a commit').fontFamily(this.uiFontFamily)
            .fontSize(12)
            .fontColor('#707070')
            .padding(12)
        }
      }
      .layoutWeight(1)
      .height('100%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#1E1E1E')
  }
}
