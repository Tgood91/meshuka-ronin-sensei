import { ethers } from 'ethers';
import { CHAINS } from '../dex/chains.js';

const ERC20_ABI = [
  'function balanceOf(address) view returns (uint256)',
  'function allowance(address owner, address spender) view returns (uint256)',
  'function approve(address spender, uint256 amount) returns (bool)',
];

/**
 * EIP-6963 multi-wallet discovery (plus legacy window.ethereum fallback).
 * Returns unsubscribe function.
 */
export function discoverWallets(onFound) {
  const seen = new Map();
  const emit = (item) => {
    if (seen.has(item.id)) return;
    seen.set(item.id, item);
    onFound(Array.from(seen.values()));
  };

  const handler = (event) => {
    const detail = event?.detail;
    if (!detail?.provider || !detail?.info) return;
    emit({
      id: detail.info.uuid || detail.info.rdns || detail.info.name,
      name: detail.info.name,
      rdns: detail.info.rdns || '',
      icon: detail.info.icon || '',
      provider: detail.provider,
    });
  };

  window.addEventListener('eip6963:announceProvider', handler);
  window.dispatchEvent(new Event('eip6963:requestProvider'));

  // Legacy injected wallet fallback if no EIP-6963 wallets announce
  const timer = setTimeout(() => {
    if (seen.size === 0 && window.ethereum) {
      const name = window.ethereum.isRabby
        ? 'Rabby Wallet'
        : window.ethereum.isCoinbaseWallet
          ? 'Coinbase Wallet'
          : window.ethereum.isMetaMask
            ? 'MetaMask'
            : 'Browser Wallet';
      emit({
        id: 'legacy-injected',
        name,
        rdns: 'injected.ethereum',
        icon: '',
        provider: window.ethereum,
      });
    }
  }, 150);

  return () => {
    clearTimeout(timer);
    window.removeEventListener('eip6963:announceProvider', handler);
  };
}

export async function connectInjectedProvider(eip1193) {
  const accounts = await eip1193.request({ method: 'eth_requestAccounts' });
  if (!accounts?.length) throw new Error('No accounts returned by wallet');
  const chainHex = await eip1193.request({ method: 'eth_chainId' });
  return {
    address: ethers.getAddress(accounts[0]),
    chainId: parseInt(chainHex, 16),
    provider: eip1193,
  };
}

export async function switchWalletChain(eip1193, chain) {
  const hexId = `0x${chain.chainId.toString(16)}`;
  try {
    await eip1193.request({ method: 'wallet_switchEthereumChain', params: [{ chainId: hexId }] });
  } catch (err) {
    if (err?.code === 4902) {
      await eip1193.request({
        method: 'wallet_addEthereumChain',
        params: [
          {
            chainId: hexId,
            chainName: chain.label,
            nativeCurrency: { name: chain.native, symbol: chain.native, decimals: 18 },
            rpcUrls: chain.rpcs,
            blockExplorerUrls: [chain.explorer],
          },
        ],
      });
    } else {
      throw err;
    }
  }
}

export async function readRpcProvider(chainKey) {
  const chain = CHAINS[chainKey];
  if (!chain) throw new Error(`Unknown chain ${chainKey}`);
  for (const url of chain.rpcs) {
    try {
      const p = new ethers.JsonRpcProvider(url, chain.chainId, { staticNetwork: true });
      await Promise.race([
        p.getBlockNumber(),
        new Promise((_, rej) => setTimeout(() => rej(new Error('rpc timeout')), 4500)),
      ]);
      return p;
    } catch {
      /* try next rpc */
    }
  }
  throw new Error(`RPC unreachable for ${chain.label}`);
}

export async function readTokenBalance(chainKey, token, address) {
  if (!address || !/^0x[0-9a-fA-F]{40}$/.test(address)) return null;
  const p = await readRpcProvider(chainKey);
  try {
    if (token.isNative) {
      return await p.getBalance(address);
    }
    const erc = new ethers.Contract(token.address, ERC20_ABI, p);
    return await erc.balanceOf(address);
  } finally {
    p.destroy?.();
  }
}

export async function readTokenAllowance(chainKey, token, owner, spender) {
  if (token.isNative) return ethers.MaxUint256;
  const p = await readRpcProvider(chainKey);
  try {
    const erc = new ethers.Contract(token.address, ERC20_ABI, p);
    return await erc.allowance(owner, spender);
  } finally {
    p.destroy?.();
  }
}

/**
 * Dry-run simulation against public RPC first (handles wallet browsers that block eth_call).
 */
export async function simulateTxOnRpc(chainKey, tx, from) {
  const p = await readRpcProvider(chainKey);
  try {
    await p.call({
      from,
      to: tx.to,
      data: tx.data,
      value: BigInt(tx.value || '0'),
    });
    return { ok: true };
  } catch (e) {
    const msg = String(e?.shortMessage || e?.reason || e?.message || 'Simulation reverted');
    if (/insufficient funds/i.test(msg)) {
      return { ok: false, reason: 'Not enough balance in this wallet to cover amount plus gas' };
    }
    return { ok: false, reason: msg.slice(0, 140) };
  } finally {
    p.destroy?.();
  }
}

export async function sendApprovalTx(eip1193, tokenAddress, spender, amount) {
  const browserProvider = new ethers.BrowserProvider(eip1193);
  const signer = await browserProvider.getSigner();
  const erc = new ethers.Contract(tokenAddress, ERC20_ABI, signer);
  const tx = await erc.approve(spender, amount);
  await tx.wait();
  return tx.hash;
}

export async function sendWalletTx(eip1193, tx) {
  const browserProvider = new ethers.BrowserProvider(eip1193);
  const signer = await browserProvider.getSigner();
  const sent = await signer.sendTransaction({
    to: tx.to,
    data: tx.data,
    value: BigInt(tx.value || '0'),
  });
  return sent;
}
