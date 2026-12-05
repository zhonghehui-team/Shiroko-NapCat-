import offset from '@/napcat-core/external/napi2native.json';
import { InstanceContext, NapCatCore } from '@/napcat-core/index';
import { PacketClientSession } from '@/napcat-core/packet/clientSession';
import { LogWrapper } from '../helper/log';

interface OffsetType {
  [key: string]: {
    recv: string;
    send: string;
  };
}

const typedOffset: OffsetType = offset;

export class NTQQPacketApi {
  context: InstanceContext;
  core: NapCatCore;
  logger: LogWrapper;
  qqVersion: string | undefined;
  pkt!: PacketClientSession;
  errStack: string[] = [];
  packetStatus: boolean = false;

  constructor (context: InstanceContext, core: NapCatCore) {
    this.context = context;
    this.core = core;
    this.logger = core.context.logger;
  }

  async initApi () {
    this.packetStatus = (await this.InitSendPacket(this.context.basicInfoWrapper.getFullQQVersion())
      .then((result) => {
        return result;
      })
      .catch((err) => {
        this.logger.logError(err);
        this.pushError(err);
        return false;
      })) && this.pkt?.available;
  }

  get available (): boolean {
    return this.pkt?.available ?? false;
  }

  get clientLogStack () {
    return [this.pkt?.clientLogStack, ...this.errStack].filter(Boolean).join('\n');
  }

  private pushError (error: unknown) {
    if (error instanceof Error) {
      this.errStack.push(error.stack || error.message);
      return;
    }
    this.errStack.push(String(error));
  }

  async InitSendPacket (qqVer: string) {
    this.qqVersion = qqVer;
    const arch = process.arch;
    const key = `${qqVer}-${arch}`;
    const table = typedOffset[key];
    if (!table) {
      const supported = Object.keys(typedOffset)
        .filter((k) => k.endsWith(`-${arch}`))
        .sort((a, b) => {
          const pa = a.slice(0, -(`-${arch}`).length).split(/[.-]/).map(Number);
          const pb = b.slice(0, -(`-${arch}`).length).split(/[.-]/).map(Number);
          for (let i = 0; i < Math.max(pa.length, pb.length); i++) {
            const da = pa[i] ?? 0;
            const db = pb[i] ?? 0;
            if (da !== db) return da - db;
          }
          return 0;
        });
      const latest = supported[supported.length - 1] ?? 'unknown';
      const err = `[Core] [Packet] 当前 QQ 版本/架构暂未适配：${key}。已支持的 ${arch} 版本（${supported.length}）：${supported.join(', ') || '无'}。最新已支持：${latest}。请安装已支持的 QQ 版本，或更新到最新 Shiroko-NapCat 发布版。`;
      this.logger.logError(err);
      this.errStack.push(err);
      return false;
    }
    if (this.core.configLoader.configData.packetBackend === 'disable') {
      const err = '[Core] [Packet] 已禁用PacketBackend，NapCat.Packet将不会加载！';
      this.logger.logError(err);
      this.errStack.push(err);
      return false;
    }
    this.pkt = new PacketClientSession(this.core);
    await this.pkt.init(process.pid, table.recv, table.send);
    if (!this.pkt.available) {
      const err = '[Core] [Packet] NativePacketClient 初始化失败，PacketBackend 发包能力不可用！';
      this.logger.logError(err);
      this.errStack.push(err);
      return false;
    }
    try {
      await this.pkt.operation.FetchRkey(3000);
    } catch (error) {
      this.logger.logError('测试Packet状态异常', error);
      this.pushError(error);
      return false;
    }
    return true;
  }
}
