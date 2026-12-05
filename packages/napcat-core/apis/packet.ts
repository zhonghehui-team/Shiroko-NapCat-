import offset from '@/napcat-core/external/napi2native.json';
import { InstanceContext, NapCatCore } from '@/napcat-core/index';
import { PacketClientSession } from '@/napcat-core/packet/clientSession';
import { LogWrapper } from '../helper/log';
import { formatOffsetMissingMessage, OffsetTable, resolveOffsetEntry } from '@/napcat-core/packet/utils/offset';

const typedOffset: OffsetTable = offset as OffsetTable;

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
    const resolved = resolveOffsetEntry(typedOffset, qqVer, arch);
    const table = resolved.entry;
    if (!table) {
      const err = formatOffsetMissingMessage('PacketBackend(Napi2Native)', resolved.key, arch, resolved.supported, resolved.latest);
      this.logger.logError(err);
      this.errStack.push(err);
      return false;
    }
    if (resolved.source === 'override') {
      this.logger.log(`[Core] [Packet] 使用外部偏移表: ${resolved.key}`);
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
